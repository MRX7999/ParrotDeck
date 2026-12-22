package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"embed"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/coder/websocket"
	"github.com/go-webauthn/webauthn/protocol"
	"github.com/go-webauthn/webauthn/webauthn"
	"golang.org/x/crypto/acme/autocert"
)

//go:embed web
var webFS embed.FS

const (
	cookieName = "__Host-deck"
	sessionTTL = 12 * time.Hour
)

type session struct {
	expires time.Time
	ctx     context.Context
	cancel  context.CancelFunc
}

type ceremony struct {
	data    *webauthn.SessionData
	kind    string
	token   string
	expires time.Time
}

type nativeCode struct {
	challenge string
	expires   time.Time
}

type server struct {
	c      config
	host   string
	origin string
	wa     *webauthn.WebAuthn
	st     *store
	helper *http.Client

	mu         sync.Mutex
	sessions   map[string]*session // by hash of the cookie value
	ceremonies map[string]ceremony
	codes      map[string]nativeCode
	challenges map[string]time.Time
	hits       map[string][]time.Time
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(v)
}

func fail(w http.ResponseWriter, code int, err error) {
	writeJSON(w, code, map[string]string{"error": err.Error()})
}

func newServer(c config, host string) (*server, error) {
	origin := c.origin(host)
	wa, err := webauthn.New(&webauthn.Config{
		RPID:          host,
		RPDisplayName: "ParrotDeck",
		RPOrigins:     []string{origin},
		AuthenticatorSelection: protocol.AuthenticatorSelection{
			ResidentKey:        protocol.ResidentKeyRequirementRequired,
			RequireResidentKey: protocol.ResidentKeyRequired(),
			UserVerification:   protocol.VerificationRequired,
		},
	})
	if err != nil {
		return nil, err
	}
	st, err := openStore(filepath.Join(c.StateDir, "passkeys.json"), c.User)
	if err != nil {
		return nil, err
	}
	sock := filepath.Join(c.RunDir, "helper.sock")
	return &server{
		c: c, host: host, origin: origin, wa: wa, st: st,
		helper: &http.Client{Timeout: 40 * time.Second, Transport: &http.Transport{
			DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
				return (&net.Dialer{}).DialContext(ctx, "unix", sock)
			}}},
		sessions: map[string]*session{}, ceremonies: map[string]ceremony{},
		codes: map[string]nativeCode{}, challenges: map[string]time.Time{}, hits: map[string][]time.Time{},
	}, nil
}

// ---- sessions

func (s *server) startSession(w http.ResponseWriter) {
	t := randToken(32)
	ctx, cancel := context.WithCancel(context.Background())
	s.mu.Lock()
	for k, v := range s.sessions {
		if time.Now().After(v.expires) {
			v.cancel()
			delete(s.sessions, k)
		}
	}
	s.sessions[hash(t)] = &session{expires: time.Now().Add(sessionTTL), ctx: ctx, cancel: cancel}
	s.mu.Unlock()
	http.SetCookie(w, &http.Cookie{Name: cookieName, Value: t, Path: "/", Secure: true, HttpOnly: true,
		SameSite: http.SameSiteStrictMode, MaxAge: int(sessionTTL.Seconds())})
}

func (s *server) session(r *http.Request) *session {
	ck, err := r.Cookie(cookieName)
	if err != nil {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	v := s.sessions[hash(ck.Value)]
	if v == nil || time.Now().After(v.expires) {
		return nil
	}
	return v
}

func (s *server) endSession(r *http.Request) {
	if ck, err := r.Cookie(cookieName); err == nil {
		s.mu.Lock()
		if v := s.sessions[hash(ck.Value)]; v != nil {
			v.cancel()
			delete(s.sessions, hash(ck.Value))
		}
		s.mu.Unlock()
	}
}

func clientIP(r *http.Request) string {
	h, _, _ := net.SplitHostPort(r.RemoteAddr)
	return h
}

// allow is a small per-address limiter for unauthenticated calls: 30 a minute.
func (s *server) allow(ip string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.hits) > 10000 {
		s.hits = map[string][]time.Time{}
	}
	keep := s.hits[ip][:0]
	for _, t := range s.hits[ip] {
		if time.Since(t) < time.Minute {
			keep = append(keep, t)
		}
	}
	if len(keep) >= 30 {
		s.hits[ip] = keep
		return false
	}
	s.hits[ip] = append(keep, time.Now())
	return true
}

// ---- WebAuthn

func (s *server) putCeremony(d *webauthn.SessionData, kind, token string) string {
	id := randToken(18)
	s.mu.Lock()
	defer s.mu.Unlock()
	for k, v := range s.ceremonies {
		if time.Now().After(v.expires) {
			delete(s.ceremonies, k)
		}
	}
	s.ceremonies[id] = ceremony{d, kind, token, time.Now().Add(5 * time.Minute)}
	return id
}

func (s *server) takeCeremony(id, kind string) (ceremony, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	v, ok := s.ceremonies[id]
	delete(s.ceremonies, id)
	if !ok || v.kind != kind || time.Now().After(v.expires) {
		return ceremony{}, errors.New("the request has expired, try again")
	}
	return v, nil
}

func (s *server) mayEnroll(r *http.Request, token string) bool {
	return s.session(r) != nil || s.c.enrollValid(token)
}

func (s *server) enrollBegin(w http.ResponseWriter, r *http.Request) {
	var q struct{ Token string }
	json.NewDecoder(r.Body).Decode(&q)
	if !s.mayEnroll(r, q.Token) {
		fail(w, 403, errors.New("the link for adding a key is invalid or has expired"))
		return
	}
	u := s.st.user()
	var ex []protocol.CredentialDescriptor
	for _, c := range u.creds {
		ex = append(ex, c.Descriptor())
	}
	opts, data, err := s.wa.BeginRegistration(u, webauthn.WithExclusions(ex))
	if err != nil {
		fail(w, 500, err)
		return
	}
	writeJSON(w, 200, map[string]any{"id": s.putCeremony(data, "enroll", q.Token), "options": opts})
}

func (s *server) enrollFinish(w http.ResponseWriter, r *http.Request) {
	cer, err := s.takeCeremony(r.URL.Query().Get("id"), "enroll")
	if err != nil {
		fail(w, 400, err)
		return
	}
	if !s.mayEnroll(r, cer.token) {
		fail(w, 403, errors.New("the link for adding a key has expired"))
		return
	}
	cred, err := s.wa.FinishRegistration(s.st.user(), *cer.data, r)
	if err != nil {
		log.Printf("enroll from %s failed: %s", clientIP(r), detail(err))
		fail(w, 400, errors.New("the key was not accepted"))
		return
	}
	name := strings.TrimSpace(r.URL.Query().Get("name"))
	if name == "" || len(name) > 80 {
		name = "Passkey"
	}
	if cer.token != "" {
		os.Remove(s.c.enrollPath())
	}
	if err := s.st.add(name, *cred); err != nil {
		fail(w, 500, err)
		return
	}
	log.Printf("passkey added from %s", clientIP(r))
	s.startSession(w)
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (s *server) loginBegin(w http.ResponseWriter, r *http.Request) {
	opts, data, err := s.wa.BeginDiscoverableLogin(webauthn.WithUserVerification(protocol.VerificationRequired))
	if err != nil {
		fail(w, 500, err)
		return
	}
	writeJSON(w, 200, map[string]any{"id": s.putCeremony(data, "login", ""), "options": opts})
}

func (s *server) loginFinish(w http.ResponseWriter, r *http.Request) {
	cer, err := s.takeCeremony(r.URL.Query().Get("id"), "login")
	if err != nil {
		fail(w, 400, err)
		return
	}
	u := s.st.user()
	cred, err := s.wa.FinishDiscoverableLogin(func(_, handle []byte) (webauthn.User, error) {
		if !bytes.Equal(handle, u.id) {
			return nil, errors.New("unknown user")
		}
		return u, nil
	}, *cer.data, r)
	if err == nil && cred.Authenticator.CloneWarning {
		err = errors.New("signature counter went backwards")
	}
	if err == nil {
		err = s.st.touch(*cred)
	}
	if err != nil {
		log.Printf("login from %s failed: %s", clientIP(r), detail(err))
		fail(w, 401, errors.New("sign-in failed: the key does not match"))
		return
	}
	log.Printf("login from %s", clientIP(r))
	s.startSession(w)
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func detail(err error) string {
	var pe *protocol.Error
	if errors.As(err, &pe) {
		return pe.Type + ": " + pe.Details + ": " + pe.DevInfo
	}
	return err.Error()
}

// ---- native app: the system browser does the passkey, the app gets the session.

func (s *server) nativeCode(w http.ResponseWriter, r *http.Request) {
	var q struct{ Challenge string }
	if json.NewDecoder(r.Body).Decode(&q) != nil || len(q.Challenge) != 43 {
		fail(w, 400, errors.New("bad challenge"))
		return
	}
	code := randToken(32)
	s.mu.Lock()
	for k, v := range s.codes {
		if time.Now().After(v.expires) {
			delete(s.codes, k)
		}
	}
	s.codes[hash(code)] = nativeCode{q.Challenge, time.Now().Add(time.Minute)}
	s.mu.Unlock()
	s.endSession(r) // the browser itself does not stay signed in
	writeJSON(w, 200, map[string]string{"code": code})
}

func (s *server) nativeExchange(w http.ResponseWriter, r *http.Request) {
	r.ParseForm()
	k := hash(r.PostForm.Get("code"))
	s.mu.Lock()
	v, ok := s.codes[k]
	delete(s.codes, k)
	s.mu.Unlock()
	sum := sha256.Sum256([]byte(r.PostForm.Get("verifier")))
	if !ok || time.Now().After(v.expires) || base64.RawURLEncoding.EncodeToString(sum[:]) != v.challenge {
		http.Error(w, "The sign-in code is not valid. Sign in again.", http.StatusForbidden)
		return
	}
	s.startSession(w)
	http.Redirect(w, r, "/", http.StatusSeeOther)
}

// ---- desktop

func (s *server) ws(w http.ResponseWriter, r *http.Request) {
	ses := s.session(r)
	vnc, err := net.DialTimeout("unix", s.c.VNC, 3*time.Second)
	if err != nil {
		fail(w, 503, errors.New("the desktop is not running yet"))
		return
	}
	defer vnc.Close()
	conn, err := websocket.Accept(w, r, &websocket.AcceptOptions{Subprotocols: []string{"binary"}, InsecureSkipVerify: true}) // Origin is checked in guard()
	if err != nil {
		return
	}
	defer conn.CloseNow()
	conn.SetReadLimit(16 << 20)
	ctx, cancel := context.WithDeadline(ses.ctx, ses.expires)
	defer cancel()
	nc := websocket.NetConn(ctx, conn, websocket.MessageBinary)
	go func() { // keep idle connections alive through NAT and notice dead ones
		t := time.NewTicker(25 * time.Second)
		defer t.Stop()
		for {
			select {
			case <-ctx.Done():
				vnc.Close()
				return
			case <-t.C:
				pc, c := context.WithTimeout(ctx, 15*time.Second)
				err := conn.Ping(pc)
				c()
				if err != nil {
					cancel()
				}
			}
		}
	}()
	done := make(chan struct{}, 2)
	go func() { io.Copy(vnc, nc); done <- struct{}{} }()
	go func() { io.Copy(nc, vnc); done <- struct{}{} }()
	<-done
}

func (s *server) callHelper(w http.ResponseWriter, path string, body any) {
	b, _ := json.Marshal(body)
	resp, err := s.helper.Post("http://helper"+path, "application/json", bytes.NewReader(b))
	if err != nil {
		log.Print(err)
		fail(w, 502, errors.New("the control service does not answer"))
		return
	}
	defer resp.Body.Close()
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(resp.StatusCode)
	io.Copy(w, resp.Body)
}

func (s *server) rdpActive() bool {
	resp, err := s.helper.Post("http://helper/rdp/state", "application/json", nil)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	var v struct{ Active bool }
	return json.NewDecoder(resp.Body).Decode(&v) == nil && v.Active
}

// ---- routing

// guard enforces same-origin on everything that changes state, plus a session where needed.
func (s *server) guard(auth bool, h http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet || r.URL.Path == "/ws" {
			if r.Header.Get("Origin") != s.origin {
				fail(w, 403, errors.New("foreign Origin"))
				return
			}
		}
		if auth && s.session(r) == nil {
			fail(w, 401, errors.New("sign-in required"))
			return
		}
		if !auth && !s.allow(clientIP(r)) {
			fail(w, 429, errors.New("too many attempts, wait a minute"))
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, 256<<10)
		h(w, r)
	}
}

// guardNative is for calls the app makes itself: they carry no Origin, the one-time code or signature is the proof.
func (s *server) guardNative(h http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if !s.allow(clientIP(r)) {
			http.Error(w, "Too many attempts, wait a minute", http.StatusTooManyRequests)
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, 4096)
		h(w, r)
	}
}

func (s *server) routes() http.Handler {
	m := http.NewServeMux()
	sub, _ := fs.Sub(webFS, "web")
	files := http.FileServerFS(sub)
	m.Handle("GET /", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-cache")
		files.ServeHTTP(w, r)
	}))
	m.HandleFunc("GET /api/state", func(w http.ResponseWriter, r *http.Request) {
		v := map[string]any{"authed": s.session(r) != nil, "enrolled": s.st.count() > 0, "host": s.host}
		if v["authed"] == true {
			v["user"] = s.c.User
			_, err := os.Stat(s.c.guestSock())
			v["guest"] = err == nil
			_, err = os.Stat("/opt/parrotdeck/bin/hypr-rdp")
			v["rdp"] = err == nil
			v["rdpActive"] = err == nil && s.rdpActive()
		}
		writeJSON(w, 200, v)
	})
	m.HandleFunc("POST /api/enroll/begin", s.guard(false, s.enrollBegin))
	m.HandleFunc("POST /api/enroll/finish", s.guard(false, s.enrollFinish))
	m.HandleFunc("POST /api/login/begin", s.guard(false, s.loginBegin))
	m.HandleFunc("POST /api/login/finish", s.guard(false, s.loginFinish))
	m.HandleFunc("POST /api/logout", s.guard(true, func(w http.ResponseWriter, r *http.Request) {
		s.endSession(r)
		http.SetCookie(w, &http.Cookie{Name: cookieName, Path: "/", Secure: true, HttpOnly: true, MaxAge: -1})
		writeJSON(w, 200, map[string]bool{"ok": true})
	}))
	m.HandleFunc("GET /api/keys", s.guard(true, func(w http.ResponseWriter, r *http.Request) {
		s.st.mu.Lock()
		defer s.st.mu.Unlock()
		out := []map[string]any{}
		for _, p := range s.st.Passkeys {
			out = append(out, map[string]any{"id": keyID(p.Cred.ID), "name": p.Name, "created": p.Created, "used": p.Used})
		}
		for _, d := range s.c.devices() {
			out = append(out, map[string]any{"id": "device-" + d.ID, "name": d.Name, "created": d.Created, "device": true})
		}
		writeJSON(w, 200, out)
	}))
	m.HandleFunc("DELETE /api/keys/{id}", s.guard(true, func(w http.ResponseWriter, r *http.Request) {
		if id, ok := strings.CutPrefix(r.PathValue("id"), "device-"); ok {
			if err := s.c.removeDevice(id); err != nil {
				fail(w, 400, errors.New("key not found"))
				return
			}
			writeJSON(w, 200, map[string]bool{"ok": true})
			return
		}
		if err := s.st.remove(r.PathValue("id")); err != nil {
			fail(w, 400, err)
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	}))
	m.HandleFunc("POST /api/rdp/open", s.guard(true, func(w http.ResponseWriter, r *http.Request) {
		s.callHelper(w, "/rdp/open", map[string]any{"ip": clientIP(r), "minutes": 10})
	}))
	m.HandleFunc("POST /api/rdp/close", s.guard(true, func(w http.ResponseWriter, r *http.Request) {
		s.callHelper(w, "/rdp/close", nil)
	}))
	m.HandleFunc("POST /api/session/restart", s.guard(true, func(w http.ResponseWriter, r *http.Request) {
		s.callHelper(w, "/session/restart", nil)
	}))
	m.HandleFunc("POST /api/native/code", s.guard(true, s.nativeCode))
	m.HandleFunc("POST /api/native/exchange", s.guardNative(s.nativeExchange))
	m.HandleFunc("POST /api/device/begin", s.guardNative(s.deviceBegin))
	m.HandleFunc("POST /api/device/finish", s.guardNative(s.deviceFinish))
	m.HandleFunc("GET /ws", s.guard(true, s.ws))
	for _, v := range []string{"GET", "PUT", "POST"} {
		m.HandleFunc(v+" /guest/", s.guest())
	}

	want, _ := url.Parse(s.origin)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Host != want.Host {
			http.Error(w, "unknown host", http.StatusMisdirectedRequest)
			return
		}
		h := w.Header()
		h.Set("Strict-Transport-Security", "max-age=31536000")
		h.Set("Content-Security-Policy", "default-src 'none'; script-src 'self'; worker-src 'self'; style-src 'self'; img-src 'self' data: blob:; connect-src 'self' data:; manifest-src 'self'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'")
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("Referrer-Policy", "no-referrer")
		h.Set("Cross-Origin-Opener-Policy", "same-origin")
		m.ServeHTTP(w, r)
	})
}

// ---- TLS and startup

func selfSigned(dir, host string) (*tls.Certificate, error) {
	key, err := newECKey()
	if err != nil {
		return nil, err
	}
	t := &x509.Certificate{SerialNumber: big.NewInt(time.Now().UnixNano()), Subject: pkix.Name{CommonName: host},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().AddDate(1, 0, 0), DNSNames: []string{host},
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	der, err := x509.CreateCertificate(rand.Reader, t, t, &key.PublicKey, key)
	if err != nil {
		return nil, err
	}
	kb, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		return nil, err
	}
	kp := pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: kb})
	cp := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	if err := writeFileAtomic(filepath.Join(dir, "selfsigned"), append(kp, cp...), 0o600); err != nil {
		return nil, err
	}
	c, err := tls.X509KeyPair(cp, kp)
	return &c, err
}

func serve(c config) error {
	acmeDir := filepath.Join(c.StateDir, "acme")
	if err := os.MkdirAll(acmeDir, 0o700); err != nil {
		return err
	}
	var problem atomic.Value // why we are not ready yet; "" once everything is up
	problem.Store("waiting for the HTTPS certificate")

	// Local health endpoint for the installer.
	hs := filepath.Join(c.RunDir, "gw", "gw.sock")
	os.Remove(hs)
	hl, err := net.Listen("unix", hs)
	if err != nil {
		return err
	}
	go http.Serve(hl, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if p := problem.Load().(string); p != "" {
			io.WriteString(w, p)
			return
		}
		io.WriteString(w, "ok")
	}))

	tc := &tls.Config{MinVersion: tls.VersionTLS12, NextProtos: []string{"h2", "http/1.1"}}
	host := c.host()
	if c.ACME {
		m := &autocert.Manager{Prompt: autocert.AcceptTOS, Cache: autocert.DirCache(acmeDir), HostPolicy: autocert.HostWhitelist(c.Hosts...)}
		h80 := &http.Server{Addr: ":80", Handler: m.HTTPHandler(nil), ReadTimeout: 10 * time.Second, WriteTimeout: 10 * time.Second}
		go func() { log.Fatal(h80.ListenAndServe()) }()
		tc.GetCertificate = m.GetCertificate
		for host == "" {
			var errs []string
			for _, h := range c.Hosts {
				if err := issue(m, h); err != nil {
					log.Printf("certificate for %s: %v", h, err)
					errs = append(errs, fmt.Sprintf("%s: %v", h, err))
					continue
				}
				host = h
				break
			}
			if host == "" {
				problem.Store("could not obtain the HTTPS certificate. " + strings.Join(errs, " | "))
				time.Sleep(3 * time.Minute)
			}
		}
	} else {
		host = c.Hosts[0]
		cert, err := selfSigned(acmeDir, host)
		if err != nil {
			return err
		}
		tc.Certificates = []tls.Certificate{*cert}
	}
	if err := writeFileAtomic(filepath.Join(c.StateDir, "host"), []byte(host), 0o644); err != nil {
		return err
	}
	s, err := newServer(c, host)
	if err != nil {
		return err
	}
	l, err := tls.Listen("tcp", c.Listen, tc)
	if err != nil {
		return err
	}
	problem.Store("")
	log.Printf("ready: %s", s.origin)
	srv := &http.Server{Handler: s.routes(), ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 2 * time.Minute,
		ErrorLog: log.New(io.Discard, "", 0)}
	return srv.Serve(l)
}

func issue(m *autocert.Manager, host string) error {
	ch := make(chan error, 1)
	go func() {
		_, err := m.GetCertificate(&tls.ClientHelloInfo{ServerName: host,
			SupportedVersions: []uint16{tls.VersionTLS13}, SupportedCurves: []tls.CurveID{tls.CurveP256},
			SignatureSchemes: []tls.SignatureScheme{tls.ECDSAWithP256AndSHA256},
			CipherSuites:     []uint16{tls.TLS_AES_128_GCM_SHA256, tls.TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256}})
		ch <- err
	}()
	select {
	case err := <-ch:
		return err
	case <-time.After(2 * time.Minute):
		return errors.New("the certificate authority did not answer within 2 minutes")
	}
}
