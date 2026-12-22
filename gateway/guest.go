package main

// The guest agent: what VMware Tools or Guest Additions do on a local virtual machine, for a remote one.
// Runs inside the desktop session as the desktop user. The gateway forwards /guest/* to it after a passkey login;
// the Finder disk talks to a second socket that is reachable over SSH only.

import (
	"archive/zip"
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"hash/fnv"
	"io"
	"io/fs"
	"log"
	"mime"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"
	"golang.org/x/net/webdav"
)

const (
	clipLimit  = 24 << 20
	gnomeFiles = "x-special/gnome-copied-files"
)

func (c config) guestSock() string { return filepath.Join(filepath.Dir(c.VNC), "guest.sock") }

// ---- gateway side

// guest passes an authenticated request on to the agent. The session's end cuts it, like the desktop itself.
func (s *server) guest() http.HandlerFunc {
	sock := s.c.guestSock()
	p := &httputil.ReverseProxy{
		Rewrite: func(r *httputil.ProxyRequest) {
			r.Out.URL.Scheme, r.Out.URL.Host = "http", "guest"
			r.Out.Header.Del("Cookie")
			r.Out.Header.Del("Origin")
		},
		Transport: &http.Transport{DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", sock)
		}},
		FlushInterval: -1,
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) {
			fail(w, 502, errors.New("guest additions do not answer"))
		},
		ErrorLog: log.New(io.Discard, "", 0),
	}
	return func(w http.ResponseWriter, r *http.Request) {
		upgrade := r.Header.Get("Upgrade") != ""
		if (upgrade || r.Method != http.MethodGet) && r.Header.Get("Origin") != s.origin {
			fail(w, 403, errors.New("foreign Origin"))
			return
		}
		ses := s.session(r)
		if ses == nil {
			fail(w, 401, errors.New("sign-in required"))
			return
		}
		ctx, cancel := context.WithDeadline(r.Context(), ses.expires)
		defer cancel()
		defer context.AfterFunc(ses.ctx, cancel)()
		p.ServeHTTP(w, r.WithContext(ctx))
	}
}

// ---- agent

type event struct {
	T     string     `json:"t"` // text, image, files, open, offer
	Text  string     `json:"text,omitempty"`
	ID    string     `json:"id,omitempty"`
	Items []fileItem `json:"items,omitempty"`
}

type fileItem struct {
	Name string `json:"name"`
	Size int64  `json:"size"`
	Dir  bool   `json:"dir,omitempty"`
	path string
}

type agent struct {
	home string
	mu   sync.Mutex
	subs map[chan event]bool
	last [32]byte // what is on the clipboard now, so that nothing is echoed back
	sets map[string][]fileItem
	pics map[string][]byte
	keep []string // ids in order of age
}

func (a *agent) send(e event) {
	a.mu.Lock()
	defer a.mu.Unlock()
	for ch := range a.subs {
		select {
		case ch <- e:
		default: // a stuck client misses the event instead of blocking everyone
		}
	}
}

// remember keeps the last few file lists and pictures; anything older can no longer be fetched.
func (a *agent) remember(items []fileItem, pic []byte) string {
	id := randToken(12)
	a.mu.Lock()
	defer a.mu.Unlock()
	if items != nil {
		a.sets[id] = items
	} else {
		a.pics[id] = pic
	}
	a.keep = append(a.keep, id)
	for len(a.keep) > 6 {
		delete(a.sets, a.keep[0])
		delete(a.pics, a.keep[0])
		a.keep = a.keep[1:]
	}
	return id
}

func sum(kind string, b []byte) [32]byte { return sha256.Sum256(append([]byte(kind+"\n"), b...)) }

func (a *agent) seen(h [32]byte) bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	same := a.last == h
	a.last = h
	return same
}

func paste(kind string) []byte {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "wl-paste", "--no-newline", "--type", kind)
	out, err := cmd.StdoutPipe()
	if err != nil || cmd.Start() != nil {
		return nil
	}
	b, _ := io.ReadAll(io.LimitReader(out, clipLimit+1))
	cancel()
	cmd.Wait()
	if len(b) > clipLimit {
		return nil
	}
	return b
}

func (a *agent) copyTo(kind string, b []byte) error {
	if kind == "text/plain;charset=utf-8" {
		a.seen(sum("text", b))
	} else {
		a.seen(sum(kind, b))
	}
	cmd := exec.Command("wl-copy", "--type", kind) // forks and serves the data until something else is copied
	cmd.Stdin = bytes.NewReader(b)
	return cmd.Run()
}

// watch runs for the life of the session: wl-paste prints one line per clipboard change.
func (a *agent) watch() {
	for {
		cmd := exec.Command("wl-paste", "--watch", "sh", "-c", `echo "${CLIPBOARD_STATE:-data}"`)
		out, err := cmd.StdoutPipe()
		if err == nil {
			err = cmd.Start()
		}
		if err == nil {
			sc := bufio.NewScanner(out)
			for first := true; sc.Scan(); first = false {
				if st := sc.Text(); !first && st == "data" { // "sensitive" is how password managers mark secrets
					a.changed()
				}
			}
			err = cmd.Wait()
		}
		log.Printf("clipboard watcher stopped: %v", err)
		time.Sleep(3 * time.Second)
	}
}

func (a *agent) changed() {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	out, _ := exec.CommandContext(ctx, "wl-paste", "--list-types").Output()
	has := map[string]bool{}
	for _, t := range strings.Fields(strings.ReplaceAll(string(out), "; ", ";")) {
		has[t] = true
	}
	switch {
	case has[gnomeFiles] || has["text/uri-list"]:
		kind := gnomeFiles
		if !has[kind] {
			kind = "text/uri-list"
		}
		b := paste(kind)
		if items := localFiles(string(b)); len(items) > 0 && !a.seen(sum(kind, b)) {
			a.send(event{T: "files", ID: a.remember(items, nil), Items: items})
			return
		}
	case has["image/png"] && !has["text/plain"] && !has["UTF8_STRING"]:
		if b := paste("image/png"); len(b) > 0 && !a.seen(sum("image/png", b)) {
			a.send(event{T: "image", ID: a.remember(nil, b)})
		}
	default:
		b := paste("text")
		if len(b) > 0 && len(b) <= 4<<20 && !a.seen(sum("text", b)) {
			a.send(event{T: "text", Text: strings.ToValidUTF8(string(b), "\uFFFD")})
		}
	}
}

func localFiles(list string) (items []fileItem) {
	for _, l := range strings.Fields(list) {
		u, err := url.Parse(l)
		if err != nil || u.Scheme != "file" || len(items) >= 200 {
			continue
		}
		if it, ok := item(u.Path); ok {
			items = append(items, it)
		}
	}
	return
}

func item(p string) (fileItem, bool) {
	st, err := os.Stat(p)
	if err != nil || !st.IsDir() && !st.Mode().IsRegular() {
		return fileItem{}, false
	}
	it := fileItem{Name: filepath.Base(p), Size: st.Size(), Dir: st.IsDir(), path: p}
	if it.Dir {
		it.Size = 0
		filepath.WalkDir(p, func(_ string, d fs.DirEntry, err error) error {
			if err == nil && d.Type().IsRegular() {
				if i, e := d.Info(); e == nil {
					it.Size += i.Size()
				}
			}
			return nil
		})
	}
	return it, true
}

func (a *agent) events(w http.ResponseWriter, r *http.Request) {
	conn, err := websocket.Accept(w, r, &websocket.AcceptOptions{InsecureSkipVerify: true})
	if err != nil {
		return
	}
	defer conn.CloseNow()
	conn.SetReadLimit(8 << 20)
	ch := make(chan event, 16)
	a.mu.Lock()
	a.subs[ch] = true
	a.mu.Unlock()
	defer func() { a.mu.Lock(); delete(a.subs, ch); a.mu.Unlock() }()
	ctx, cancel := context.WithCancel(r.Context())
	go func() {
		defer cancel()
		for {
			var e event
			if wsjson.Read(ctx, conn, &e) != nil {
				return
			}
			if e.T == "text" && e.Text != "" {
				if err := a.copyTo("text/plain;charset=utf-8", []byte(e.Text)); err != nil {
					log.Printf("wl-copy: %v", err)
				}
			}
		}
	}()
	t := time.NewTicker(25 * time.Second)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case e := <-ch:
			if wsjson.Write(ctx, conn, e) != nil {
				return
			}
		case <-t.C:
			pc, c := context.WithTimeout(ctx, 20*time.Second)
			err := conn.Ping(pc)
			c()
			if err != nil {
				return
			}
		}
	}
}

// audio streams what the desktop plays as raw 16-bit samples. Silence is not sent.
func (a *agent) audio(w http.ResponseWriter, r *http.Request) {
	rate, ch := "48000", "2"
	if r.URL.Query().Get("low") != "" {
		rate, ch = "24000", "1"
	}
	conn, err := websocket.Accept(w, r, &websocket.AcceptOptions{InsecureSkipVerify: true})
	if err != nil {
		return
	}
	defer conn.CloseNow()
	ctx := conn.CloseRead(r.Context())
	cmd := exec.CommandContext(ctx, "parec", "--raw", "--format=s16le", "--rate="+rate, "--channels="+ch, "--latency-msec=40", "--client-name=ParrotDeck", "-d", "@DEFAULT_MONITOR@")
	out, err := cmd.StdoutPipe()
	if err != nil || cmd.Start() != nil {
		conn.Close(websocket.StatusInternalError, "no audio")
		return
	}
	defer cmd.Wait()
	q := make(chan []byte, 25)
	go func() {
		defer close(q)
		for {
			b := make([]byte, 3840)
			n, err := io.ReadFull(out, b)
			if err != nil {
				return
			}
			if len(bytes.Trim(b[:n], "\x00")) == 0 {
				continue
			}
			select {
			case q <- b[:n]:
			default: // the link is slower than the sound: skip instead of lagging behind
			}
		}
	}()
	for b := range q {
		if conn.Write(ctx, websocket.MessageBinary, b) != nil {
			return
		}
	}
}

// ---- files

func safeName(n string) (string, error) {
	n = path.Base("/" + strings.ReplaceAll(n, "\\", "/"))
	if n == "/" || n == "." || n == ".." || strings.ContainsRune(n, 0) || len(n) > 240 {
		return "", errors.New("invalid file name")
	}
	return n, nil
}

func (a *agent) dropDir() string {
	b, _ := exec.Command("xdg-user-dir", "DOWNLOAD").Output()
	if d := strings.TrimSpace(string(b)); d != "" && d != a.home {
		return d
	}
	return filepath.Join(a.home, "Downloads")
}

func (a *agent) batchDir(id string) (string, bool) {
	if len(id) < 8 || len(id) > 40 || strings.Trim(id, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789") != "" {
		return "", false
	}
	return filepath.Join(a.home, ".cache", "parrotdeck", "clip", id), true
}

// upload stores one file: in Downloads when it was dropped on the window, or next to its batch when it is being pasted.
func (a *agent) upload(w http.ResponseWriter, r *http.Request) {
	name, err := safeName(r.URL.Query().Get("name"))
	if err != nil {
		fail(w, 400, err)
		return
	}
	dir := a.dropDir()
	if id := r.URL.Query().Get("batch"); id != "" {
		d, ok := a.batchDir(id)
		if !ok {
			fail(w, 400, errors.New("bad batch"))
			return
		}
		dir = d
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		fail(w, 500, err)
		return
	}
	var st syscall.Statfs_t
	if syscall.Statfs(dir, &st) == nil && r.ContentLength > int64(st.Bavail)*int64(st.Bsize)-(512<<20) {
		fail(w, 507, errors.New("not enough space on the Parrot disk"))
		return
	}
	tmp, err := os.CreateTemp(dir, ".upload-*")
	if err != nil {
		fail(w, 500, err)
		return
	}
	defer os.Remove(tmp.Name())
	n, err := io.Copy(tmp, r.Body)
	if e := tmp.Close(); err == nil {
		err = e
	}
	if err != nil || r.ContentLength >= 0 && n != r.ContentLength {
		fail(w, 400, errors.New("the file arrived incomplete"))
		return
	}
	os.Chmod(tmp.Name(), 0o644)
	ext := filepath.Ext(name)
	to := filepath.Join(dir, name)
	for i := 2; ; i++ { // Link fails when the name is taken, so nothing is ever overwritten
		err = os.Link(tmp.Name(), to)
		if !errors.Is(err, fs.ErrExist) || i > 999 {
			break
		}
		to = filepath.Join(dir, fmt.Sprintf("%s (%d)%s", strings.TrimSuffix(name, ext), i, ext))
	}
	if err != nil {
		fail(w, 500, err)
		return
	}
	writeJSON(w, 200, map[string]string{"path": to})
}

// pasteBatch puts the uploaded batch on the clipboard, so the file manager can paste it anywhere.
func (a *agent) pasteBatch(w http.ResponseWriter, r *http.Request) {
	dir, ok := a.batchDir(r.URL.Query().Get("batch"))
	l, err := os.ReadDir(dir)
	if !ok || err != nil || len(l) == 0 {
		fail(w, 400, errors.New("nothing to paste"))
		return
	}
	s := "copy"
	for _, e := range l {
		s += "\n" + (&url.URL{Scheme: "file", Path: filepath.Join(dir, e.Name())}).String()
	}
	// Older batches are gone from the clipboard, so their copies are no longer needed.
	all, _ := os.ReadDir(filepath.Dir(dir))
	for _, e := range all {
		if e.Name() != filepath.Base(dir) {
			os.RemoveAll(filepath.Join(filepath.Dir(dir), e.Name()))
		}
	}
	if err := a.copyTo(gnomeFiles, []byte(s)); err != nil {
		fail(w, 500, err)
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (a *agent) setImage(w http.ResponseWriter, r *http.Request) {
	b, err := io.ReadAll(http.MaxBytesReader(w, r.Body, clipLimit))
	if err != nil || http.DetectContentType(b) != "image/png" {
		fail(w, 400, errors.New("a PNG picture up to 24 MB is needed"))
		return
	}
	if err := a.copyTo("image/png", b); err != nil {
		fail(w, 500, err)
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (a *agent) image(w http.ResponseWriter, r *http.Request) {
	a.mu.Lock()
	b := a.pics[r.PathValue("id")]
	a.mu.Unlock()
	if b == nil {
		fail(w, 404, errors.New("the picture is no longer on the clipboard"))
		return
	}
	w.Header().Set("Content-Type", "image/png")
	w.Header().Set("Cache-Control", "no-store")
	w.Write(b)
}

// file gives out only what the user copied or sent inside Parrot; folders go as a zip archive.
func (a *agent) file(w http.ResponseWriter, r *http.Request) {
	var n int
	_, err := fmt.Sscanf(r.PathValue("n"), "%d", &n)
	a.mu.Lock()
	l := a.sets[r.PathValue("id")]
	a.mu.Unlock()
	if err != nil || n < 0 || n >= len(l) {
		fail(w, 404, errors.New("the file is no longer offered, copy it again"))
		return
	}
	it := l[n]
	name := it.Name
	if it.Dir {
		name += ".zip"
	}
	h := w.Header()
	h.Set("Cache-Control", "no-store")
	h.Set("Content-Disposition", mime.FormatMediaType("attachment", map[string]string{"filename": name}))
	if !it.Dir {
		f, err := os.Open(it.path)
		if err != nil {
			fail(w, 404, errors.New("the file did not open"))
			return
		}
		defer f.Close()
		h.Set("Content-Type", "application/octet-stream")
		http.ServeContent(w, r, "", time.Time{}, f)
		return
	}
	h.Set("Content-Type", "application/zip")
	z := zip.NewWriter(w)
	err = filepath.WalkDir(it.path, func(p string, d fs.DirEntry, err error) error {
		if err != nil || !d.Type().IsRegular() {
			return nil
		}
		rel, _ := filepath.Rel(filepath.Dir(it.path), p)
		f, err := os.Open(p)
		if err != nil {
			return nil
		}
		defer f.Close()
		e, err := z.Create(filepath.ToSlash(rel))
		if err == nil {
			_, err = io.Copy(e, f)
		}
		return err
	})
	if err == nil {
		z.Close()
	} else {
		panic(http.ErrAbortHandler) // a cut archive must not look complete
	}
}

// share is what `deck-open` calls: links open and files download on the device that is looking at the desktop.
func (a *agent) share(w http.ResponseWriter, r *http.Request) {
	var args []string
	if json.NewDecoder(r.Body).Decode(&args) != nil {
		http.Error(w, "bad request", 400)
		return
	}
	a.mu.Lock()
	n := len(a.subs)
	a.mu.Unlock()
	if n == 0 {
		http.Error(w, "no device is connected to the desktop right now", 503)
		return
	}
	var items []fileItem
	for _, s := range args {
		if u, err := url.Parse(s); err == nil && (u.Scheme == "http" || u.Scheme == "https") {
			a.send(event{T: "open", Text: s})
		} else if it, ok := item(s); ok {
			items = append(items, it)
		} else {
			http.Error(w, "neither a file nor a link: "+s, 400)
			return
		}
	}
	if len(items) > 0 {
		a.send(event{T: "offer", ID: a.remember(items, nil), Items: items})
	}
}

func (a *agent) routes() *http.ServeMux {
	m := http.NewServeMux()
	m.HandleFunc("GET /guest/events", a.events)
	m.HandleFunc("GET /guest/audio", a.audio)
	m.HandleFunc("GET /guest/image/{id}", a.image)
	m.HandleFunc("PUT /guest/image", a.setImage)
	m.HandleFunc("GET /guest/file/{id}/{n}", a.file)
	m.HandleFunc("PUT /guest/upload", a.upload)
	m.HandleFunc("POST /guest/paste", a.pasteBatch)
	m.HandleFunc("POST /share", a.share) // not under /guest, so the gateway never forwards it
	return m
}

// ---- the Parrot disk in Finder

// homeFS is the user's home. Finder's own litter (.DS_Store, ._name) is kept in memory and never reaches the disk.
type homeFS struct {
	webdav.Dir
	junk webdav.FileSystem
}

func (h homeFS) at(n string) (webdav.FileSystem, string) {
	if b := path.Base(n); b == ".DS_Store" || strings.HasPrefix(b, "._") {
		x := fnv.New64a()
		io.WriteString(x, path.Clean(n))
		return h.junk, fmt.Sprintf("/%x%s", x.Sum64(), b)
	}
	return h.Dir, n
}
func (h homeFS) OpenFile(c context.Context, n string, f int, p os.FileMode) (webdav.File, error) {
	s, n := h.at(n)
	return s.OpenFile(c, n, f, p)
}
func (h homeFS) Stat(c context.Context, n string) (os.FileInfo, error) {
	s, n := h.at(n)
	return s.Stat(c, n)
}
func (h homeFS) RemoveAll(c context.Context, n string) error {
	s, n := h.at(n)
	return s.RemoveAll(c, n)
}
func (h homeFS) Rename(c context.Context, from, to string) error {
	a, from := h.at(from)
	b, to := h.at(to)
	if _, same := a.(webdav.Dir); same != func() bool { _, d := b.(webdav.Dir); return d }() {
		return os.ErrPermission
	}
	return a.Rename(c, from, to)
}

func listenUnix(p string, mode os.FileMode) (net.Listener, error) {
	os.Remove(p)
	l, err := net.Listen("unix", p)
	if err == nil {
		err = os.Chmod(p, mode)
	}
	return l, err
}

func runGuest(c config) error {
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	a := &agent{home: home, subs: map[chan event]bool{}, sets: map[string][]fileItem{}, pics: map[string][]byte{}}
	l, err := listenUnix(c.guestSock(), 0o660)
	if err != nil {
		return err
	}
	run := os.Getenv("XDG_RUNTIME_DIR")
	dl, err := listenUnix(filepath.Join(run, "parrotdeck-dav.sock"), 0o600)
	if err != nil {
		return err
	}
	// The path carries a secret: on the Mac the disk is a local port, which other programs there can see.
	kf := filepath.Join(home, ".local", "state", "parrotdeck-dav.key")
	key, _ := os.ReadFile(kf)
	if len(key) < 20 {
		key = []byte(randToken(24))
		os.MkdirAll(filepath.Dir(kf), 0o700)
		if err := os.WriteFile(kf, key, 0o600); err != nil {
			return err
		}
	}
	go http.Serve(dl, &webdav.Handler{Prefix: "/" + string(key), FileSystem: homeFS{webdav.Dir(home), webdav.NewMemFS()}, LockSystem: webdav.NewMemLS()})
	go a.watch()
	return http.Serve(l, a.routes())
}

// runOpen is the command line behind deck-open.
func runOpen(c config, args []string) error {
	for i, s := range args {
		if !strings.Contains(s, "://") {
			p, err := filepath.Abs(s)
			if err != nil {
				return err
			}
			args[i] = p
		} else if u, err := url.Parse(s); err == nil && u.Scheme == "file" {
			args[i] = u.Path
		}
	}
	b, _ := json.Marshal(args)
	h := &http.Client{Timeout: 30 * time.Second, Transport: &http.Transport{DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "unix", c.guestSock())
	}}}
	r, err := h.Post("http://guest/share", "application/json", bytes.NewReader(b))
	if err != nil {
		return err
	}
	defer r.Body.Close()
	if t, _ := io.ReadAll(r.Body); r.StatusCode != 200 {
		return errors.New(strings.TrimSpace(string(t)))
	}
	return nil
}

// runPipe joins stdin/stdout with a unix socket: one SSH channel per connection.
func runPipe(sock string) error {
	n, err := net.Dial("unix", sock)
	if err != nil {
		return err
	}
	go func() { io.Copy(n, os.Stdin); n.(*net.UnixConn).CloseWrite() }()
	_, err = io.Copy(os.Stdout, n)
	return err
}
