// Background Context, single-project durable task inbox. No shell or agent execution.
package main

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

type object = map[string]any
type Task struct {
	ID      int64  `json:"id"`
	Source  string `json:"source"`
	Ref     string `json:"ref"`
	Goal    string `json:"goal"`
	Harness string `json:"harness,omitempty"`
	Created string `json:"created"`
}
type Snapshot struct {
	Project string `json:"project"`
	Items   []Task `json:"tasks"`
}
type Hub struct {
	hooks                              *webhookInbox
	mu                                 sync.Mutex
	file                               string
	data                               Snapshot
	token, telegram, plaud, chat, user string
}

var key = regexp.MustCompile("^[A-Za-z0-9][A-Za-z0-9_.:-]{0,119}$")
var marker = regexp.MustCompile(`(?i)^\s*(?:\[[0-9:]+\]\s*)?(?:[^·\n]{1,60}\s*·\s*)?(?:/task\s+|(?:завдання|задача|task)\s*[:—-]\s*)(.+)$`)
var bad = errors.New("invalid or duplicate task")

func present(a, b string) bool {
	return a != "" && subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1
}
func openHub(dir, project string) (*Hub, error) {
	if !key.MatchString(project) {
		return nil, errors.New("invalid BC_PROJECT")
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, err
	}
	h := &Hub{file: filepath.Join(dir, "inbox.json"), data: Snapshot{project, []Task{}}}
	b, err := os.ReadFile(h.file)
	if errors.Is(err, os.ErrNotExist) {
		return h, nil
	}
	if err != nil || json.Unmarshal(b, &h.data) != nil || h.data.Project != project {
		return nil, errors.New("cannot read inbox or project changed")
	}
	for i, t := range h.data.Items {
		if t.ID != int64(i+1) || t.Goal == "" {
			return nil, errors.New("inbox integrity error")
		}
	}
	return h, nil
}
func (h *Hub) save(d Snapshot) error {
	dir := filepath.Dir(h.file)
	f, err := os.CreateTemp(dir, ".pending-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if err = json.NewEncoder(f).Encode(d); err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if err = os.Rename(f.Name(), h.file); err != nil {
		return err
	}
	if root, e := os.Open(dir); e == nil {
		_ = root.Sync()
		_ = root.Close()
	}
	return nil
}
func (h *Hub) add(source, ref, harness string, goals []string) ([]int64, error) {
	if !key.MatchString(ref) || len(goals) == 0 || len(goals) > 32 || (harness != "" && !key.MatchString(harness)) {
		return nil, bad
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	next := h.data
	prior := 0
	for _, v := range next.Items {
		if idx := strings.LastIndexByte(v.Ref, '.'); idx >= 0 && v.Source == source && v.Ref[:idx] == ref {
			prior++
		}
	}
	if prior != 0 && prior != len(goals) {
		return nil, bad
	}
	ids := []int64{}
	for i, s := range goals {
		s = strings.TrimSpace(s)
		if s == "" || utf8.RuneCountInString(s) > 1200 || strings.ContainsRune(s, 0) {
			return nil, bad
		}
		id := fmt.Sprintf("%s.%d", ref, i+1)
		var existing int64
		for _, v := range next.Items {
			if v.Source == source && v.Ref == id {
				if v.Goal != s || v.Harness != harness {
					return nil, bad
				}
				existing = v.ID
				break
			}
		}
		if existing == 0 {
			if len(next.Items) >= 10000 {
				return nil, errors.New("queue limit")
			}
			existing = int64(len(next.Items) + 1)
			next.Items = append(next.Items, Task{existing, source, id, s, harness, time.Now().UTC().Format(time.RFC3339)})
		}
		ids = append(ids, existing)
	}
	if len(next.Items) > len(h.data.Items) {
		if err := h.save(next); err != nil {
			return nil, err
		}
		h.data = next
	}
	return ids, nil
}
func (h *Hub) page(after int64) object {
	h.mu.Lock()
	defer h.mu.Unlock()
	items := []Task{}
	for _, t := range h.data.Items {
		if t.ID > after {
			items = append(items, t)
			if len(items) == 25 {
				break
			}
		}
	}
	return object{"project": h.data.Project, "tasks": items}
}
func reply(w http.ResponseWriter, code int, data any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(data)
}
func decode(w http.ResponseWriter, r *http.Request, v any) bool {
	d := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20))
	d.UseNumber()
	if d.Decode(v) != nil || d.Decode(new(any)) != io.EOF {
		reply(w, 400, object{"error": "invalid JSON"})
		return false
	}
	return true
}

type Message struct {
	ID   int64  `json:"message_id"`
	Text string `json:"text"`
	Chat struct {
		ID   int64  `json:"id"`
		Kind string `json:"type"`
	} `json:"chat"`
	From struct {
		ID  int64 `json:"id"`
		Bot bool  `json:"is_bot"`
	} `json:"from"`
}
type Update struct {
	ID      int64   `json:"update_id"`
	Message Message `json:"message"`
}

func (h *Hub) allowed(m Message) bool {
	return strconv.FormatInt(m.Chat.ID, 10) == h.chat && strconv.FormatInt(m.From.ID, 10) == h.user
}
func (h *Hub) fromTelegram(u Update) ([]int64, error) {
	m := u.Message
	if u.ID <= 0 || m.ID <= 0 || m.From.Bot || m.From.ID <= 0 || m.Chat.ID == 0 || !h.allowed(m) {
		return nil, nil
	}
	return h.enqueue(u)
}
func (h *Hub) enqueue(u Update) ([]int64, error) {
	m := u.Message
	cmd, goal, ok := strings.Cut(strings.TrimSpace(m.Text), " ")
	if !ok || cmd != "/task" {
		return nil, nil
	}
	var harness string
	goal = strings.TrimSpace(goal)
	if strings.HasPrefix(goal, "@") {
		name, rest, ok := strings.Cut(goal, " ")
		if !ok || len(name) < 2 {
			return nil, bad
		}
		harness = name[1:]
		goal = rest
	}
	return h.add("telegram", fmt.Sprintf("%d:%d", u.ID, m.ID), harness, []string{goal})
}

type Plaud struct {
	Recording string   `json:"recording_id"`
	Text      string   `json:"transcript"`
	Tasks     []string `json:"tasks"`
	Harness   string   `json:"harness"`
}

func (h *Hub) fromPlaud(p Plaud) ([]int64, error) {
	if p.Text != "" && len(p.Tasks) > 0 {
		return nil, bad
	}
	for _, line := range strings.Split(p.Text, "\n") {
		if match := marker.FindStringSubmatch(line); match != nil {
			p.Tasks = append(p.Tasks, match[1])
		}
	}
	return h.add("plaud", p.Recording, p.Harness, p.Tasks)
}
func (h *Hub) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path == "/healthz" && r.Method == "GET" {
		reply(w, 200, object{"ready": true})
		return
	}
	if r.Method != "POST" {
		w.Header().Set("Allow", "POST")
		w.WriteHeader(405)
		return
	}
	if r.Header.Get("Origin") != "" || r.URL.RawQuery != "" {
		w.WriteHeader(403)
		return
	}
	unauth := func() { w.WriteHeader(401) }
	var ids []int64
	var err error
	switch r.URL.Path {
	case "/webhook":
		h.webhook(w, r)
		return
	case "/mcp":
		if !present("Bearer "+h.token, r.Header.Get("Authorization")) || h.token == "" {
			unauth()
			return
		}
		h.rpc(w, r)
		return
	case "/telegram":
		if !present(h.telegram, r.Header.Get("X-Telegram-Bot-Api-Secret-Token")) {
			unauth()
			return
		}
		var u Update
		if !decode(w, r, &u) {
			return
		}
		ids, err = h.fromTelegram(u)
		// A permanent format error must not produce an endless delivery loop.
		if err == bad {
			reply(w, 200, object{"accepted": false})
			return
		}
	case "/plaud":
		if h.plaud == "" || !present("Bearer "+h.plaud, r.Header.Get("Authorization")) {
			unauth()
			return
		}
		var p Plaud
		if !decode(w, r, &p) {
			return
		}
		ids, err = h.fromPlaud(p)
	default:
		w.WriteHeader(404)
		return
	}
	if err == bad {
		reply(w, 422, object{"error": "check reference and explicit tasks"})
		return
	}
	if err != nil {
		reply(w, 503, object{"error": "storage unavailable"})
		return
	}
	reply(w, 200, object{"accepted": len(ids) > 0, "ids": ids})
}
func env(k, f string) string {
	if s := os.Getenv(k); s != "" {
		return s
	}
	return f
}
func generate() string { var b [32]byte; rand.Read(b[:]); return hex.EncodeToString(b[:]) }
func main() {
	if len(os.Args) == 2 && os.Args[1] == "init" {
		f, err := os.OpenFile(".env", os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
		if err != nil {
			log.Fatal(err)
		}
		_, err = fmt.Fprintf(f, `BC_PROJECT=personal
BC_TOKEN=%s
BC_TELEGRAM_SECRET=%s
BC_TELEGRAM_BOT_TOKEN=
BC_TELEGRAM_PAIR_CODE=%s
BC_CHAT_ID=
BC_USER_ID=
BC_PLAUD_TOKEN=%s
BC_WEBHOOK_TOKEN=%s
BC_WEBHOOK_PROJECTS=
`, generate(), generate(), generate()[:32], generate(), generate())
		if err != nil || f.Close() != nil {
			log.Fatal("write .env")
		}
		return
	}
	if len(os.Args) == 2 && os.Args[1] == "health" {
		client := http.Client{Timeout: 3 * time.Second}
		res, err := client.Get("http://" + strings.Replace(env("BC_ADDR", "127.0.0.1:8787"), "0.0.0.0:", "127.0.0.1:", 1) + "/healthz")
		if err != nil || res.StatusCode != 200 {
			os.Exit(1)
		}
		res.Body.Close()
		return
	}
	h, err := openHub(env("BC_DATA", "data"), env("BC_PROJECT", "personal"))
	if err != nil {
		log.Fatal(err)
	}
	h.token = os.Getenv("BC_TOKEN")
	h.telegram = os.Getenv("BC_TELEGRAM_SECRET")
	h.plaud = os.Getenv("BC_PLAUD_TOKEN")
	h.chat = os.Getenv("BC_CHAT_ID")
	h.user = os.Getenv("BC_USER_ID")
	if err = h.configureWebhooks(os.Getenv("BC_WEBHOOK_TOKEN"), os.Getenv("BC_WEBHOOK_PROJECTS"), os.Getenv("BC_TELEGRAM_BOT_TOKEN"), os.Getenv("BC_TELEGRAM_PAIR_CODE")); err != nil {
		log.Fatal(err)
	}
	if h.chat == "" || h.user == "" {
		h.telegram = ""
	}
	if len(h.token) < 32 || h.plaud != "" && (len(h.plaud) < 32 || h.plaud == h.token) || h.telegram != "" && (len(h.telegram) < 32 || h.telegram == h.token || h.telegram == h.plaud) {
		log.Fatal("set separate 32+ character secrets")
	}
	if token := os.Getenv("BC_TELEGRAM_BOT_TOKEN"); token != "" {
		b, e := newBot(h, token, os.Getenv("BC_TELEGRAM_PAIR_CODE"))
		if e != nil {
			log.Fatal(e)
		}
		h.telegram = ""
		go b.run()
	}
	server := &http.Server{Addr: env("BC_ADDR", "127.0.0.1:8787"), Handler: h, ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 15 * time.Second, WriteTimeout: 20 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16384}
	log.Printf("Background Context inbox on %s", server.Addr)
	log.Fatal(server.ListenAndServe())
}
