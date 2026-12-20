package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"
)

const (
	hookBodyLimit = 64 << 10
	hookPageSize  = 5 // leave room for both MCP content representations under the Mac's 1 MiB limit
	hookCapacity  = 10000
)

type webhookEvent struct {
	ID      int64  `json:"id"`
	Source  string `json:"source"`
	EventID string `json:"event_id"`
	Action  string `json:"action"`
	Text    string `json:"text"`
	Title   string `json:"title,omitempty"`
	Created string `json:"created"`
}

// Project selection is by an explicit allowlist, never by the foreground Mac project.
// The legacy task snapshot and cursor are deliberately independent.
type webhookInbox struct {
	token    string
	projects map[string]*eventStore
}
type eventStore struct {
	mu     sync.Mutex
	dir    string
	ids    map[string]int64
	window time.Time
	writes int
}

func (h *Hub) configureWebhooks(token, extra string, reserved ...string) error {
	if token != "" {
		if len(token) < 32 || len(token) > 256 || strings.IndexFunc(token, func(r rune) bool { return r < 33 || r > 126 }) >= 0 {
			return errors.New("invalid BC_WEBHOOK_TOKEN")
		}
		for _, v := range append(reserved, h.token, h.plaud, h.telegram) {
			if token == v {
				return errors.New("BC_WEBHOOK_TOKEN must be a separate secret")
			}
		}
	}
	projects := []string{h.data.Project}
	if extra != "" {
		projects = append(projects, strings.Split(extra, ",")...)
	}
	if len(projects) > 32 {
		return errors.New("too many webhook projects")
	}
	hooks := &webhookInbox{token: token, projects: map[string]*eventStore{}}
	for _, name := range projects {
		name = strings.TrimSpace(name)
		if !key.MatchString(name) || hooks.projects[name] != nil {
			return errors.New("invalid or repeated webhook project")
		}
		dir := filepath.Join(filepath.Dir(h.file), fmt.Sprintf("webhooks-%x", sha256.Sum256([]byte(name))))
		s := &eventStore{dir: dir, ids: map[string]int64{}}
		if err := s.restore(); err != nil {
			return errors.New("cannot restore webhook inbox")
		}
		hooks.projects[name] = s
	}
	h.hooks = hooks
	return nil
}

func validText(s string, limit int, multiline bool) bool {
	if strings.TrimSpace(s) == "" || utf8.RuneCountInString(s) > limit {
		return false
	}
	for _, c := range s {
		if multiline && (c == '\n' || c == '\r' || c == '\t') {
			continue
		}
		if unicode.IsControl(c) || c == utf8.RuneError || (!multiline && (c == '\u2028' || c == '\u2029')) {
			return false
		}
	}
	return true
}
func (e webhookEvent) valid() bool {
	if !key.MatchString(e.EventID) || (e.Title != "" && !validText(e.Title, 160, false)) {
		return false
	}
	switch e.Action {
	case "task":
		return validText(e.Text, 1200, true)
	case "context":
		return validText(e.Text, 12000, true)
	}
	return false
}

// Decode tokens rather than a struct to reject duplicate, differently cased,
// unknown, nested and non-string inputs instead of coercing them.
func parseHook(raw []byte) (string, webhookEvent, string) {
	var e webhookEvent
	invalid := func() (string, webhookEvent, string) { return "", webhookEvent{}, "invalid_json" }
	if !utf8.Valid(raw) {
		return invalid()
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	if t, err := d.Token(); err != nil || t != json.Delim('{') {
		return invalid()
	}
	fields := map[string]string{}
	for d.More() {
		k, err := d.Token()
		field, ok := k.(string)
		if err != nil || !ok {
			return invalid()
		}
		switch field {
		case "project", "event_id", "action", "title", "text":
		default:
			return "", e, "unknown_field"
		}
		if _, seen := fields[field]; seen {
			return "", e, "duplicate_field"
		}
		v, err := d.Token()
		if err != nil {
			return invalid()
		}
		s, ok := v.(string)
		if !ok {
			return "", e, "expected_string"
		}
		fields[field] = s
	}
	if end, err := d.Token(); err != nil || end != json.Delim('}') {
		return invalid()
	}
	if _, err := d.Token(); err != io.EOF {
		return invalid()
	}
	e = webhookEvent{EventID: fields["event_id"], Action: fields["action"], Title: fields["title"], Text: fields["text"]}
	if _, provided := fields["title"]; provided && e.Title == "" {
		return "", e, "invalid_fields"
	}
	if !key.MatchString(fields["project"]) || !e.valid() {
		return "", e, "invalid_fields"
	}
	return fields["project"], e, ""
}

func (s *eventStore) file(id int64) string {
	return filepath.Join(s.dir, fmt.Sprintf("%05d.json", id))
}
func (s *eventStore) read(id int64) (webhookEvent, error) {
	var e webhookEvent
	b, err := os.ReadFile(s.file(id))
	if err != nil {
		return e, err
	}
	if json.Unmarshal(b, &e) != nil || e.ID != id || !e.valid() || e.Source != "webhook" {
		return e, errors.New("invalid webhook record")
	}
	if _, err = time.Parse(time.RFC3339, e.Created); err != nil {
		return e, err
	}
	return e, nil
}

func (s *eventStore) restore() error {
	files, err := os.ReadDir(s.dir)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	// ReadDir sorts these fixed-width names, so a gap or duplicate fails closed.
	for _, f := range files {
		if strings.HasPrefix(f.Name(), ".pending-") {
			continue
		}
		id := int64(len(s.ids) + 1)
		if id > hookCapacity || !f.Type().IsRegular() || f.Name() != filepath.Base(s.file(id)) {
			return bad
		}
		event, err := s.read(id)
		if err != nil || s.ids[event.EventID] != 0 {
			return bad
		}
		s.ids[event.EventID] = id
	}
	return nil
}

// A second instance may briefly overlap a rolling deployment. Pick up any
// immutable records it committed, then compete for the next unused number.
func (s *eventStore) refresh() error {
	for {
		id := int64(len(s.ids) + 1)
		e, err := s.read(id)
		if errors.Is(err, os.ErrNotExist) {
			return nil
		}
		if err != nil || s.ids[e.EventID] != 0 || id > hookCapacity {
			return bad
		}
		s.ids[e.EventID] = id
	}
}

func syncDirectory(dir string) error {
	f, err := os.Open(dir)
	if err != nil {
		return err
	}
	defer f.Close()
	return f.Sync()
}

func (s *eventStore) persist(e webhookEvent) error {
	if err := os.Mkdir(s.dir, 0700); err == nil {
		if err = syncDirectory(filepath.Dir(s.dir)); err != nil {
			return err
		}
	} else if !errors.Is(err, os.ErrExist) {
		return err
	}
	f, err := os.CreateTemp(s.dir, ".pending-")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if err = json.NewEncoder(f).Encode(e); err == nil {
		err = f.Sync()
	}
	ce := f.Close()
	if err != nil {
		return err
	}
	if ce != nil {
		return ce
	}
	// Atomic create-if-absent. Never overwrite a concurrently accepted event.
	if err = os.Link(f.Name(), s.file(e.ID)); err != nil {
		return err
	}
	return syncDirectory(s.dir)
}

var (
	hookConflict = errors.New("event_conflict")
	hookFull     = errors.New("queue_full")
	hookRate     = errors.New("rate_limited")
)

func (s *eventStore) add(e webhookEvent) (int64, bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for {
		if err := s.refresh(); err != nil {
			return 0, false, err
		}
		if id := s.ids[e.EventID]; id != 0 {
			old, err := s.read(id)
			if err != nil {
				return 0, false, err
			}
			if old.EventID != e.EventID || old.Action != e.Action || old.Text != e.Text || old.Title != e.Title {
				return 0, false, hookConflict
			}
			return id, true, syncDirectory(s.dir)
		}
		if len(s.ids) >= hookCapacity {
			return 0, false, hookFull
		}
		if time.Since(s.window) >= time.Minute {
			s.window = time.Now()
			s.writes = 0
		}
		if s.writes >= 60 {
			return 0, false, hookRate
		}
		e.ID = int64(len(s.ids) + 1)
		e.Source = "webhook"
		e.Created = time.Now().UTC().Format(time.RFC3339)
		err := s.persist(e)
		if errors.Is(err, os.ErrExist) {
			continue
		}
		if err != nil {
			return 0, false, err
		}
		s.ids[e.EventID] = e.ID
		s.writes++
		return e.ID, false, nil
	}
}

func (h *Hub) webhookPage(project string, after int64) (object, error) {
	if h.hooks == nil || h.hooks.projects[project] == nil {
		return nil, bad
	}
	s := h.hooks.projects[project]
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.refresh(); err != nil {
		return nil, err
	}
	if after < 0 || after > int64(len(s.ids)) {
		return nil, bad
	}
	events := []webhookEvent{}
	for i := after + 1; i <= int64(len(s.ids)) && len(events) < hookPageSize; i++ {
		e, err := s.read(i)
		if err != nil {
			return nil, err
		}
		if s.ids[e.EventID] != i {
			return nil, errors.New("event mismatch")
		}
		events = append(events, e)
	}
	return object{"project": project, "events": events}, nil
}

func (h *Hub) webhook(w http.ResponseWriter, r *http.Request) {
	fail := func(code int, reason string) { reply(w, code, object{"error": reason}) }
	if h.hooks == nil || h.hooks.token == "" {
		fail(404, "disabled")
		return
	}
	if len(r.Header.Values("Authorization")) != 1 || !present("Bearer "+h.hooks.token, r.Header.Get("Authorization")) {
		w.Header().Set("WWW-Authenticate", "Bearer")
		fail(401, "unauthorized")
		return
	}
	mt, p, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil || mt != "application/json" || len(r.Header.Values("Content-Type")) != 1 || (p["charset"] != "" && !strings.EqualFold(p["charset"], "utf-8")) || r.Header.Get("Content-Encoding") != "" {
		fail(415, "expected_json")
		return
	}
	raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, hookBodyLimit))
	if err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			fail(413, "body_too_large")
		} else {
			fail(400, "invalid_body")
		}
		return
	}
	project, e, reason := parseHook(raw)
	if reason != "" {
		if reason == "invalid_fields" {
			fail(422, reason)
		} else {
			fail(400, reason)
		}
		return
	}
	store := h.hooks.projects[project]
	if store == nil {
		fail(422, "unknown_project")
		return
	}
	id, dup, err := store.add(e)
	switch err {
	case nil:
		status := http.StatusCreated
		if dup {
			status = http.StatusOK
		}
		reply(w, status, object{"accepted": true, "id": id, "duplicate": dup})
	case hookConflict:
		fail(409, err.Error())
	case hookFull:
		fail(507, err.Error())
	case hookRate:
		w.Header().Set("Retry-After", "60")
		fail(429, err.Error())
	default:
		fail(503, "storage_unavailable")
	}
}
