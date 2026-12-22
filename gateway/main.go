// parrotdeck-gw: the only public door to the droplet.
//
//	serve         HTTPS + passkeys + WebSocket bridge to the local VNC socket (unprivileged)
//	helper        opens RDP for one address after a passkey login (root, unix socket)
//	enroll-token  prints a one-time passkey enrolment link (run over SSH)
//	guest         clipboard, files, sound and links between Parrot and your device (desktop user)
//	open          sends links and files to the connected device
//	device-add    trusts the Secure Enclave key of one device (run over SSH)
package main

import (
	"fmt"
	"log"
	"os"
	"path/filepath"
	"strings"
)

type config struct {
	Hosts    []string // candidates; the first one that gets a certificate is kept forever
	User     string
	UID      string
	ACME     bool
	StateDir string
	VNC      string
	RunDir   string
	Listen   string
	Origin   string // lab override, e.g. https://localhost:8443
}

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func loadConfig() config {
	run := env("DECK_RUN", "/run/parrotdeck")
	return config{
		Hosts:    strings.Split(env("DECK_HOST", "localhost"), ","),
		User:     env("DECK_USER", "parrot"),
		UID:      env("DECK_UID", "1000"),
		ACME:     env("DECK_ACME", "1") == "1",
		StateDir: env("DECK_STATE", "/var/lib/parrotdeck/gateway"),
		VNC:      env("DECK_VNC", run+"/vnc/vnc.sock"),
		RunDir:   run,
		Listen:   env("DECK_LISTEN", ":443"),
		Origin:   os.Getenv("DECK_ORIGIN"),
	}
}

// host returns the hostname chosen earlier, or "" if no certificate was issued yet.
func (c config) host() string {
	b, err := os.ReadFile(filepath.Join(c.StateDir, "host"))
	if err != nil {
		return ""
	}
	h := strings.TrimSpace(string(b))
	for _, x := range c.Hosts {
		if x == h {
			return h
		}
	}
	return "" // the configured name changed
}

func (c config) origin(host string) string {
	if c.Origin != "" {
		return c.Origin
	}
	return "https://" + host
}

func main() {
	log.SetFlags(0)
	cmd := "serve"
	if len(os.Args) > 1 {
		cmd = os.Args[1]
	}
	c := loadConfig()
	var err error
	switch cmd {
	case "serve":
		err = serve(c)
	case "helper":
		err = runHelper(c)
	case "enroll-token":
		err = printEnrollToken(c)
	case "device-add":
		if len(os.Args) < 5 {
			err = fmt.Errorf("usage: parrotdeck-gw device-add <id> <key> <name>")
		} else {
			err = c.addDevice(os.Args[2], os.Args[3], strings.Join(os.Args[4:], " "))
		}
	case "guest":
		err = runGuest(c)
	case "open":
		err = runOpen(c, os.Args[2:])
	case "pipe":
		if len(os.Args) != 3 {
			err = fmt.Errorf("usage: parrotdeck-gw pipe <socket>")
		} else {
			err = runPipe(os.Args[2])
		}
	default:
		err = fmt.Errorf("usage: parrotdeck-gw serve|helper|enroll-token|device-add|guest|open|pipe")
	}
	if err != nil {
		log.Fatal(err)
	}
}
