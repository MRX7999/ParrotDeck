package main

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/go-webauthn/webauthn/webauthn"
)

func randToken(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return base64.RawURLEncoding.EncodeToString(b)
}

func hash(s string) string {
	h := sha256.Sum256([]byte(s))
	return hex.EncodeToString(h[:])
}

func writeFileAtomic(path string, data []byte, mode os.FileMode) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".tmp-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if err := f.Chmod(mode); err == nil {
		_, err = f.Write(data)
	}
	if err == nil {
		err = f.Sync()
	}
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}

type passkey struct {
	Name    string              `json:"name"`
	Created time.Time           `json:"created"`
	Used    time.Time           `json:"used"`
	Cred    webauthn.Credential `json:"cred"`
}

// store keeps the single owner of the desktop and their passkeys on disk.
type store struct {
	mu       sync.Mutex
	path     string
	UserID   []byte    `json:"userID"`
	Name     string    `json:"name"`
	Passkeys []passkey `json:"passkeys"`
}

func openStore(path, name string) (*store, error) {
	s := &store{path: path}
	b, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		s.UserID = make([]byte, 32)
		if _, err := rand.Read(s.UserID); err != nil {
			return nil, err
		}
		s.Name = name
		return s, s.save()
	}
	if err != nil {
		return nil, err
	}
	return s, json.Unmarshal(b, s)
}

func (s *store) save() error {
	b, err := json.MarshalIndent(s, "", " ")
	if err != nil {
		return err
	}
	return writeFileAtomic(s.path, b, 0o600)
}

func (s *store) user() *owner {
	s.mu.Lock()
	defer s.mu.Unlock()
	o := &owner{id: s.UserID, name: s.Name}
	for _, p := range s.Passkeys {
		o.creds = append(o.creds, p.Cred)
	}
	return o
}

func (s *store) count() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.Passkeys)
}

func (s *store) add(name string, c webauthn.Credential) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.Passkeys = append(s.Passkeys, passkey{Name: name, Created: time.Now().UTC(), Cred: c})
	return s.save()
}

func (s *store) touch(c webauthn.Credential) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	for i := range s.Passkeys {
		if string(s.Passkeys[i].Cred.ID) == string(c.ID) {
			s.Passkeys[i].Cred = c
			s.Passkeys[i].Used = time.Now().UTC()
			return s.save()
		}
	}
	return errors.New("passkey was removed")
}

func (s *store) remove(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.Passkeys) < 2 {
		return errors.New("the last key cannot be removed")
	}
	for i := range s.Passkeys {
		if keyID(s.Passkeys[i].Cred.ID) == id {
			s.Passkeys = append(s.Passkeys[:i], s.Passkeys[i+1:]...)
			return s.save()
		}
	}
	return errors.New("key not found")
}

func keyID(b []byte) string { return base64.RawURLEncoding.EncodeToString(b) }

type owner struct {
	id    []byte
	name  string
	creds []webauthn.Credential
}

func (o *owner) WebAuthnID() []byte                         { return o.id }
func (o *owner) WebAuthnName() string                       { return o.name }
func (o *owner) WebAuthnDisplayName() string                { return o.name }
func (o *owner) WebAuthnCredentials() []webauthn.Credential { return o.creds }

// Enrolment token: written over SSH, single use, 15 minutes.
type enroll struct {
	Hash    string    `json:"hash"`
	Expires time.Time `json:"expires"`
}

const enrollTTL = 15 * time.Minute

func (c config) enrollPath() string { return filepath.Join(c.StateDir, "enroll.json") }

func (c config) enrollValid(token string) bool {
	b, err := os.ReadFile(c.enrollPath())
	if err != nil || token == "" {
		return false
	}
	var e enroll
	if json.Unmarshal(b, &e) != nil || time.Now().After(e.Expires) {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(e.Hash), []byte(hash(token))) == 1
}

func printEnrollToken(c config) error {
	host := c.host()
	if host == "" {
		return errors.New("certificate is not ready yet")
	}
	t := randToken(32)
	b, _ := json.Marshal(enroll{Hash: hash(t), Expires: time.Now().Add(enrollTTL).UTC()})
	if err := writeFileAtomic(c.enrollPath(), b, 0o600); err != nil {
		return err
	}
	// The fragment never reaches server logs.
	fmt.Printf("%s/#enroll=%s\n", c.origin(host), t)
	return nil
}
