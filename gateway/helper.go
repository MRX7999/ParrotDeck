package main

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strconv"
	"sync"
	"time"
)

const rdpUser = "deck"

type rdpGrant struct {
	Host     string    `json:"host"`
	Port     int       `json:"port"`
	User     string    `json:"user"`
	Password string    `json:"password"`
	IP       string    `json:"ip"`
	Expires  time.Time `json:"expires"`
}

type helper struct {
	c       config
	mu      sync.Mutex
	expires time.Time
	running bool
}

func run(ctx context.Context, name string, args ...string) error {
	out, err := exec.CommandContext(ctx, name, args...).CombinedOutput()
	if err != nil {
		return fmt.Errorf("%s: %w: %s", name, err, bytes.TrimSpace(out))
	}
	return nil
}

func (h *helper) userctl(ctx context.Context, args ...string) error {
	a := []string{"-u", h.c.User, "--", "env", "XDG_RUNTIME_DIR=/run/user/" + h.c.UID, "systemctl", "--user"}
	return run(ctx, "runuser", append(a, args...)...)
}

func runHelper(c config) error {
	h := &helper{c: c}
	ctx := context.Background()
	h.userctl(ctx, "stop", "deck-rdp.service") // a restarted helper starts from the closed state

	sock := filepath.Join(c.RunDir, "helper.sock")
	os.Remove(sock)
	l, err := net.Listen("unix", sock)
	if err != nil {
		return err
	}
	g, err := user.LookupGroup("parrotdeck")
	if err != nil {
		return err
	}
	gid, _ := strconv.Atoi(g.Gid)
	if err := os.Chown(sock, 0, gid); err != nil {
		return err
	}
	if err := os.Chmod(sock, 0o660); err != nil {
		return err
	}
	go h.reap()
	mux := http.NewServeMux()
	mux.HandleFunc("POST /rdp/open", h.open)
	mux.HandleFunc("POST /rdp/close", h.close)
	mux.HandleFunc("POST /rdp/state", func(w http.ResponseWriter, r *http.Request) {
		h.mu.Lock()
		defer h.mu.Unlock()
		writeJSON(w, 200, map[string]bool{"active": h.running})
	})
	mux.HandleFunc("POST /session/restart", func(w http.ResponseWriter, r *http.Request) {
		if err := run(r.Context(), "systemctl", "restart", "--no-block", "parrotdeck-session.service"); err != nil {
			fail(w, 500, err)
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	})
	log.Printf("helper: %s", sock)
	return http.Serve(l, mux)
}

func (h *helper) open(w http.ResponseWriter, r *http.Request) {
	var q struct {
		IP      string `json:"ip"`
		Minutes int    `json:"minutes"`
	}
	if err := json.NewDecoder(r.Body).Decode(&q); err != nil {
		fail(w, 400, err)
		return
	}
	ip, err := netip.ParseAddr(q.IP)
	if err != nil {
		fail(w, 400, err)
		return
	}
	ip = ip.Unmap()
	if q.Minutes < 1 || q.Minutes > 60 {
		q.Minutes = 10
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if _, err := os.Stat("/opt/parrotdeck/bin/hypr-rdp"); err != nil {
		fail(w, 501, errors.New("the RDP server is not installed"))
		return
	}
	pass := randToken(15)
	if err := h.writeSecrets(pass); err != nil {
		fail(w, 500, err)
		return
	}
	if err := h.userctl(r.Context(), "restart", "deck-rdp.service"); err != nil {
		fail(w, 500, err)
		return
	}
	set := "rdp4"
	if ip.Is6() {
		set = "rdp6"
	}
	for _, s := range []string{"rdp4", "rdp6"} {
		run(r.Context(), "nft", "flush", "set", "inet", "parrotdeck", s)
	}
	if err := run(r.Context(), "nft", "add", "element", "inet", "parrotdeck", set,
		fmt.Sprintf("{ %s timeout %dm }", ip, q.Minutes)); err != nil {
		fail(w, 500, err)
		return
	}
	h.running = true
	h.expires = time.Now().Add(time.Duration(q.Minutes) * time.Minute)
	for i := 0; i < 40; i++ { // do not hand out credentials before the port answers
		if conn, err := net.DialTimeout("tcp", "127.0.0.1:3389", 250*time.Millisecond); err == nil {
			conn.Close()
			writeJSON(w, 200, rdpGrant{Host: h.c.host(), Port: 3389, User: rdpUser, Password: pass, IP: ip.String(), Expires: h.expires.UTC()})
			return
		}
		time.Sleep(250 * time.Millisecond)
	}
	h.stop(r.Context())
	fail(w, 500, errors.New("the RDP server did not answer on port 3389"))
}

func (h *helper) close(w http.ResponseWriter, r *http.Request) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.stop(r.Context())
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (h *helper) stop(ctx context.Context) {
	for _, s := range []string{"rdp4", "rdp6"} {
		run(ctx, "nft", "flush", "set", "inet", "parrotdeck", s)
	}
	h.userctl(ctx, "stop", "deck-rdp.service")
	os.Remove(filepath.Join(h.c.RunDir, "rdp", "password"))
	h.running = false
}

// reap stops the RDP server once its window has expired and nobody is connected.
func (h *helper) reap() {
	for range time.Tick(30 * time.Second) {
		h.mu.Lock()
		if h.running && time.Now().After(h.expires) {
			out, err := exec.Command("ss", "-Htn", "state", "established", "sport", "=", ":3389").Output()
			if err == nil && len(bytes.TrimSpace(out)) == 0 {
				h.stop(context.Background())
				log.Print("helper: RDP window closed")
			}
		}
		h.mu.Unlock()
	}
}

// writeSecrets gives hypr-rdp a fresh password and the gateway's own certificate,
// so RDP clients see a name they can verify.
func (h *helper) writeSecrets(pass string) error {
	u, err := user.Lookup(h.c.User)
	if err != nil {
		return err
	}
	gid, _ := strconv.Atoi(u.Gid)
	certPEM, keyPEM, err := h.certificate()
	if err != nil {
		return err
	}
	dir := filepath.Join(h.c.RunDir, "rdp")
	for name, data := range map[string][]byte{"password": []byte(pass), "cert.pem": certPEM, "key.pem": keyPEM} {
		p := filepath.Join(dir, name)
		if err := writeFileAtomic(p, data, 0o640); err != nil {
			return err
		}
		if err := os.Chown(p, 0, gid); err != nil {
			return err
		}
	}
	return nil
}

func (h *helper) certificate() (cert, key []byte, err error) {
	host := h.c.host()
	b, err := os.ReadFile(filepath.Join(h.c.StateDir, "acme", host))
	if err != nil {
		b, err = os.ReadFile(filepath.Join(h.c.StateDir, "acme", "selfsigned"))
	}
	if err != nil {
		return nil, nil, fmt.Errorf("no certificate for %q: %w", host, err)
	}
	for {
		var blk *pem.Block
		blk, b = pem.Decode(b)
		if blk == nil {
			break
		}
		switch blk.Type {
		case "CERTIFICATE":
			cert = append(cert, pem.EncodeToMemory(blk)...)
		case "EC PRIVATE KEY":
			k, err := x509.ParseECPrivateKey(blk.Bytes)
			if err != nil {
				return nil, nil, err
			}
			der, err := x509.MarshalPKCS8PrivateKey(k)
			if err != nil {
				return nil, nil, err
			}
			key = pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})
		}
	}
	if cert == nil || key == nil {
		return nil, nil, errors.New("incomplete certificate file")
	}
	return cert, key, nil
}

func newECKey() (*ecdsa.PrivateKey, error) { return ecdsa.GenerateKey(elliptic.P256(), rand.Reader) }
