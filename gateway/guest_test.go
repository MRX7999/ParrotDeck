package main

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"golang.org/x/net/webdav"
)

func testAgent(t *testing.T) (*agent, *httptest.Server) {
	h := t.TempDir()
	t.Setenv("PATH", "") // no xdg-user-dir, wl-copy: Downloads is the fallback
	a := &agent{home: h, subs: map[chan event]bool{}, sets: map[string][]fileItem{}, pics: map[string][]byte{}}
	s := httptest.NewServer(a.routes())
	t.Cleanup(s.Close)
	return a, s
}

func do(t *testing.T, method, u, body string) (int, string) {
	r, _ := http.NewRequest(method, u, strings.NewReader(body))
	resp, err := http.DefaultClient.Do(r)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, string(b)
}

func TestUploadNeverOverwritesOrEscapes(t *testing.T) {
	a, s := testAgent(t)
	for i := 0; i < 2; i++ {
		if c, b := do(t, "PUT", s.URL+"/guest/upload?name=..%2F..%2Fa.txt", "x"); c != 200 {
			t.Fatal(c, b)
		}
	}
	for _, n := range []string{"a.txt", "a (2).txt"} {
		if b, err := os.ReadFile(filepath.Join(a.home, "Downloads", n)); err != nil || string(b) != "x" {
			t.Fatal(n, err)
		}
	}
	for _, q := range []string{"name=..", "name=", "name=a&batch=..%2F..%2Fxxxxxxxx", "name=a&batch=ab"} {
		if c, _ := do(t, "PUT", s.URL+"/guest/upload?"+q, "x"); c != 400 {
			t.Fatal(q, c)
		}
	}
}

func TestOnlyOfferedFilesAreServed(t *testing.T) {
	a, s := testAgent(t)
	d := filepath.Join(a.home, "Отчёт 1")
	os.MkdirAll(d, 0o755)
	os.WriteFile(filepath.Join(d, "f.txt"), []byte("hello"), 0o644)
	items := localFiles("copy\nfile://" + strings.ReplaceAll(d, " ", "%20") + "/f.txt\nfile:///nonexistent\nhttp://x/y")
	if len(items) != 1 || items[0].Size != 5 {
		t.Fatal(items)
	}
	dir, _ := item(d)
	id := a.remember(append(items, dir), nil)
	if c, b := do(t, "GET", s.URL+"/guest/file/"+id+"/0", ""); c != 200 || b != "hello" {
		t.Fatal(c, b)
	}
	if c, b := do(t, "GET", s.URL+"/guest/file/"+id+"/1", ""); c != 200 || !strings.HasPrefix(b, "PK") {
		t.Fatal(c)
	}
	for _, p := range []string{"/2", "/-1", "/x"} {
		if c, _ := do(t, "GET", s.URL+"/guest/file/"+id+p, ""); c != 404 {
			t.Fatal(p, c)
		}
	}
	for i := 0; i < 6; i++ {
		a.remember(nil, []byte("p"))
	}
	if c, _ := do(t, "GET", s.URL+"/guest/file/"+id+"/0", ""); c != 404 {
		t.Fatal("old offers must expire")
	}
}

func TestFinderLitterStaysInMemory(t *testing.T) {
	h := homeFS{webdav.Dir(t.TempDir()), webdav.NewMemFS()}
	c := context.Background()
	for _, n := range []string{"/._a", "/.DS_Store", "/a"} {
		f, err := h.OpenFile(c, n, os.O_CREATE|os.O_RDWR, 0o644)
		if err != nil {
			t.Fatal(n, err)
		}
		f.Close()
		if _, err := h.Stat(c, n); err != nil {
			t.Fatal(n, err)
		}
	}
	if l, _ := os.ReadDir(string(h.Dir)); len(l) != 1 {
		t.Fatal(l)
	}
	if h.Rename(c, "/._a", "/._b") != nil || h.Rename(c, "/a", "/._c") == nil {
		t.Fatal("rename")
	}
}

func TestGuestNeedsSession(t *testing.T) {
	s, err := newServer(config{Hosts: []string{"a.test"}, StateDir: t.TempDir(), RunDir: t.TempDir(), VNC: t.TempDir() + "/vnc.sock"}, "a.test")
	if err != nil {
		t.Fatal(err)
	}
	for _, q := range [][3]string{{"GET", "", "401"}, {"PUT", "", "403"}, {"PUT", "https://evil", "403"}, {"PUT", "https://a.test", "401"}} {
		r := httptest.NewRequest(q[0], "https://a.test/guest/upload?name=a", nil)
		if q[1] != "" {
			r.Header.Set("Origin", q[1])
		}
		w := httptest.NewRecorder()
		s.routes().ServeHTTP(w, r)
		if w.Result().Status[:3] != q[2] {
			t.Fatal(q, w.Code)
		}
	}
}
