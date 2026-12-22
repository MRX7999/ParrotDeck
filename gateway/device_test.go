package main

import (
	"crypto/ecdsa"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
)

func TestDeviceLogin(t *testing.T) {
	c := config{Hosts: []string{"deck.test"}, User: "parrot", StateDir: t.TempDir(), RunDir: t.TempDir()}
	s, err := newServer(c, "deck.test")
	if err != nil {
		t.Fatal(err)
	}
	h := s.routes()
	post := func(path string, v url.Values) *httptest.ResponseRecorder {
		r := httptest.NewRequest("POST", "https://deck.test"+path, strings.NewReader(v.Encode()))
		r.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w
	}
	key, _ := newECKey()
	other, _ := newECKey()
	der, _ := x509.MarshalPKIXPublicKey(&key.PublicKey)
	const id = "11111111-aaaa"
	if w := post("/api/device/begin", url.Values{"device": {id}}); w.Code != 404 {
		t.Fatalf("unknown device: %d", w.Code)
	}
	if err := c.addDevice("../x", "", ""); err == nil {
		t.Fatal("path traversal accepted")
	}
	if err := c.addDevice(id, base64.RawURLEncoding.EncodeToString(der), "iPad"); err != nil {
		t.Fatal(err)
	}
	try := func(k *ecdsa.PrivateKey, host string, twice bool) int {
		var v struct{ Challenge string }
		json.Unmarshal(post("/api/device/begin", url.Values{"device": {id}}).Body.Bytes(), &v)
		sum := sha256.Sum256(deviceMessage(host, id, v.Challenge))
		sig, _ := ecdsa.SignASN1(rand.Reader, k, sum[:])
		f := url.Values{"device": {id}, "challenge": {v.Challenge}, "signature": {base64.RawURLEncoding.EncodeToString(sig)}}
		w := post("/api/device/finish", f)
		if twice {
			w = post("/api/device/finish", f)
		}
		if w.Code == http.StatusSeeOther && len(w.Result().Cookies()) != 1 {
			t.Fatal("no session cookie")
		}
		return w.Code
	}
	if g := try(key, "deck.test", false); g != http.StatusSeeOther {
		t.Fatalf("good login: %d", g)
	}
	for name, g := range map[string]int{"wrong key": try(other, "deck.test", false), "wrong host": try(key, "evil.test", false), "replay": try(key, "deck.test", true)} {
		if g != http.StatusForbidden {
			t.Errorf("%s: %d", name, g)
		}
	}
	if err := c.removeDevice(id); err != nil {
		t.Fatal(err)
	}
	if w := post("/api/device/begin", url.Values{"device": {id}}); w.Code != 404 {
		t.Fatalf("removed device: %d", w.Code)
	}
}
