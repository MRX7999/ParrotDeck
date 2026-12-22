package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"time"
)

// A device key lives in the Secure Enclave of one Mac or iPad and signs only after Face ID, Touch ID or the device
// passcode. The app uses it on the Tor route, where the system passkey window cannot reach the server.
// Keys get here over SSH only.
type device struct {
	ID      string    `json:"id"`
	Name    string    `json:"name"`
	Key     []byte    `json:"key"` // PKIX DER, P-256
	Created time.Time `json:"created"`
}

var deviceID = regexp.MustCompile(`^[A-Za-z0-9-]{8,64}$`)

func (c config) devicePath(id string) string { return filepath.Join(c.StateDir, "devices", id+".json") }

func (d device) public() (*ecdsa.PublicKey, error) {
	k, err := x509.ParsePKIXPublicKey(d.Key)
	if err != nil {
		return nil, err
	}
	p, ok := k.(*ecdsa.PublicKey)
	if !ok || p.Curve != elliptic.P256() {
		return nil, errors.New("not a P-256 key")
	}
	return p, nil
}

func (c config) addDevice(id, key, name string) error {
	if !deviceID.MatchString(id) {
		return errors.New("bad device id")
	}
	der, err := base64.RawURLEncoding.DecodeString(key)
	if err != nil {
		return err
	}
	if r := []rune(name); len(r) > 60 {
		name = string(r[:60])
	}
	d := device{ID: id, Name: name, Key: der, Created: time.Now().UTC()}
	if _, err := d.public(); err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(c.devicePath(id)), 0o700); err != nil {
		return err
	}
	b, _ := json.Marshal(d)
	return writeFileAtomic(c.devicePath(id), b, 0o600)
}

func (c config) device(id string) (device, error) {
	var d device
	if !deviceID.MatchString(id) {
		return d, os.ErrNotExist
	}
	b, err := os.ReadFile(c.devicePath(id))
	if err != nil {
		return d, err
	}
	return d, json.Unmarshal(b, &d)
}

func (c config) devices() []device {
	names, _ := filepath.Glob(c.devicePath("*"))
	var out []device
	for _, n := range names {
		var d device
		if b, err := os.ReadFile(n); err == nil && json.Unmarshal(b, &d) == nil {
			out = append(out, d)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Created.Before(out[j].Created) })
	return out
}

func (c config) removeDevice(id string) error {
	if !deviceID.MatchString(id) {
		return os.ErrNotExist
	}
	return os.Remove(c.devicePath(id))
}

func (s *server) deviceBegin(w http.ResponseWriter, r *http.Request) {
	r.ParseForm()
	if _, err := s.c.device(r.PostForm.Get("device")); err != nil {
		fail(w, 404, errors.New("устройство не зарегистрировано"))
		return
	}
	t := randToken(32)
	s.mu.Lock()
	for k, v := range s.challenges {
		if time.Now().After(v) {
			delete(s.challenges, k)
		}
	}
	s.challenges[t] = time.Now().Add(3 * time.Minute)
	s.mu.Unlock()
	writeJSON(w, 200, map[string]string{"challenge": t})
}

// deviceMessage binds the signature to this server and this purpose.
func deviceMessage(host, id, challenge string) []byte {
	return []byte("ParrotDeck device sign-in\n" + host + "\n" + id + "\n" + challenge)
}

func (s *server) deviceFinish(w http.ResponseWriter, r *http.Request) {
	r.ParseForm()
	id, ch := r.PostForm.Get("device"), r.PostForm.Get("challenge")
	s.mu.Lock()
	until, ok := s.challenges[ch]
	delete(s.challenges, ch)
	s.mu.Unlock()
	d, err := s.c.device(id)
	if err == nil && (!ok || time.Now().After(until)) {
		err = errors.New("stale challenge")
	}
	var pub *ecdsa.PublicKey
	if err == nil {
		pub, err = d.public()
	}
	if err == nil {
		sig, _ := base64.RawURLEncoding.DecodeString(r.PostForm.Get("signature"))
		sum := sha256.Sum256(deviceMessage(s.host, id, ch))
		if !ecdsa.VerifyASN1(pub, sum[:], sig) {
			err = errors.New("bad signature")
		}
	}
	if err != nil {
		log.Printf("device login from %s failed: %v", clientIP(r), err)
		http.Error(w, "Вход не выполнен. Попробуйте ещё раз.", http.StatusForbidden)
		return
	}
	log.Printf("device login: %s", d.Name)
	s.startSession(w)
	http.Redirect(w, r, "/", http.StatusSeeOther)
}
