package main

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

func sample(t *testing.T) *Hub {
	t.Helper()
	h, err := openHub(t.TempDir(), "personal")
	if err != nil {
		t.Fatal(err)
	}
	h.token, h.plaud, h.telegram = generate(), generate(), generate()
	h.chat, h.user = "-100", "17"
	return h
}
func submit(t *testing.T, h *Hub, route, secret, text string, status int, want string) {
	t.Helper()
	req := httptest.NewRequest("POST", route, strings.NewReader(text))
	if route == "/telegram" {
		req.Header.Set("X-Telegram-Bot-Api-Secret-Token", secret)
	} else {
		req.Header.Set("Authorization", "Bearer "+secret)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != status || !strings.Contains(w.Body.String(), want) {
		t.Fatalf("%d: %s", w.Code, w.Body.String())
	}
}
func TestTelegramGuard(t *testing.T) {
	h := sample(t)
	u := `{"update_id":82,"message":{"message_id":3,"chat":{"id":-100},"from":{"id":17},"text":"/task @codex Check PR"}}`
	for _, body := range []string{strings.Replace(u, "-100", "-101", 1), strings.Replace(u, "17", "18", 1), strings.Replace(u, "17", "17,\"is_bot\":true", 1), strings.Replace(u, "/task", "hello", 1)} {
		submit(t, h, "/telegram", h.telegram, body, 200, "false")
	}
	submit(t, h, "/telegram", h.token, u, 401, "")
	if len(h.data.Items) != 0 {
		t.Fatal("authorization bypass")
	}
	for i := 0; i < 2; i++ {
		submit(t, h, "/telegram", h.telegram, u, 200, "true")
	}
	if len(h.data.Items) != 1 || h.data.Items[0].Harness != "codex" || h.data.Items[0].Goal != "Check PR" {
		t.Fatal(h.data.Items)
	}
}
func TestPlaudBatch(t *testing.T) {
	h := sample(t)
	b := `{"recording_id":"call1","transcript":"confidential discussion\n[01:15] Max · Завдання: План дій\n/task Check PR\n"}`
	submit(t, h, "/plaud", h.token, b, 401, "")
	submit(t, h, "/plaud", h.plaud, b, 200, "[1,2]")
	submit(t, h, "/plaud", h.plaud, b, 200, "[1,2]")
	submit(t, h, "/plaud", h.plaud, `{"recording_id":"call1","tasks":["План дій"]}`, 422, "")
	submit(t, h, "/plaud", h.plaud, `{"recording_id":"call2","tasks":["valid",""]}`, 422, "")
	data, err := os.ReadFile(h.file)
	if err != nil || strings.Contains(string(data), "confidential") || strings.Contains(string(data), h.plaud) {
		t.Fatal("unexpected stored data")
	}
	info, _ := os.Stat(h.file)
	if info.Mode().Perm() != 0600 {
		t.Fatal(info.Mode())
	}
	h2, e := openHub(filepath.Dir(h.file), "personal")
	if e != nil || len(h2.data.Items) != 2 {
		t.Fatal("restart")
	}
	if _, e := openHub(filepath.Dir(h.file), "another"); e == nil {
		t.Fatal("cross-project")
	}
}
func TestMCP(t *testing.T) {
	h := sample(t)
	submit(t, h, "/mcp", "", "{}", 401, "")
	submit(t, h, "/mcp", h.plaud, "{}", 401, "")
	submit(t, h, "/mcp?token=x", h.token, "{}", 403, "")
	submit(t, h, "/mcp", h.token, "{} {}", 400, "")
	submit(t, h, "/mcp", h.token, `{"jsonrpc":"2.0","id":1,"method":"initialize"}`, 200, "protocolVersion")
	submit(t, h, "/mcp", h.token, `{"jsonrpc":"2.0","method":"notifications/initialized"}`, 202, "")
	submit(t, h, "/mcp", h.token, `{"jsonrpc":"2.0","id":"a","method":"tools/list"}`, 200, "bc_tasks")
	call := func(tool, args, want string) {
		submit(t, h, "/mcp", h.token, `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"`+tool+`","arguments":`+args+"}}", 200, want)
	}
	call("bc_tasks", `{"after":-1}`, "error")
	call("bc_submit", `{"ref":"z","goal":"Read","harness":4}`, "error")
	call("bc_submit", `{"ref":"z","goal":"Read"}`, "draft")
	call("bc_submit", `{"ref":"z","goal":"Edit"}`, "error")
	call("bc_plaud", `{"recording_id":"r","tasks":["Test"]}`, "draft")
	call("bc_tasks", `{"after":1}`, "Test")
}
func TestContentionAndPages(t *testing.T) {
	h := sample(t)
	var group sync.WaitGroup
	for i := 0; i < 36; i++ {
		group.Add(1)
		go func() {
			defer group.Done()
			if _, e := h.add("mcp", "dup", "", []string{"Check"}); e != nil {
				t.Error(e)
			}
			h.page(0)
		}()
	}
	group.Wait()
	var rows []string
	for i := 0; i < 32; i++ {
		rows = append(rows, "Review")
	}
	if _, err := h.add("plaud", "all", "", rows); err != nil {
		t.Fatal(err)
	}
	if len(h.page(0)["tasks"].([]Task)) != 25 || len(h.page(25)["tasks"].([]Task)) != 8 {
		t.Fatal("pages")
	}
	h.file = filepath.Join(h.file, "unavailable")
	if _, err := h.add("mcp", "err", "", []string{"Error"}); err == nil || len(h.data.Items) != 33 {
		t.Fatal("uncommitted update")
	}
}

type mockTransport func(*http.Request) (*http.Response, error)

func (f mockTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
func TestTelegramPairAndPoll(t *testing.T) {
	h := sample(t)
	h.chat = ""
	h.user = ""
	code := generate()[:32]
	token := "123456:" + generate()
	b, e := newBot(h, token, code)
	if e != nil {
		t.Fatal(e)
	}
	events := []object{}
	for i, text := range []string{"/task early", "/start wrong", "/start " + code, "/start " + code, "/task stranger", "/task @review Confirm design"} {
		id := int64(15)
		if i == 4 {
			id++
		}
		kind := "private"
		if i == 2 {
			kind = "group"
		}
		events = append(events, object{"update_id": i + 1, "message": object{"message_id": i + 1, "chat": object{"id": id, "type": kind}, "from": object{"id": id}, "text": text}})
	}
	receipts := 0
	b.client.Transport = mockTransport(func(r *http.Request) (*http.Response, error) {
		var body []byte
		if strings.HasSuffix(r.URL.Path, "/getUpdates") {
			body, _ = json.Marshal(object{"ok": true, "result": events})
		} else if strings.HasSuffix(r.URL.Path, "/sendMessage") {
			var result object
			json.NewDecoder(r.Body).Decode(&result)
			if result["chat_id"] != float64(15) {
				t.Fatal("unexpected reply")
			}
			receipts++
			body = []byte("{}")
		} else {
			t.Fatal("invalid method")
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(string(body)))}, nil
	})
	if err := b.poll(); err != nil || receipts != 2 || len(h.data.Items) != 1 || h.data.Items[0].Harness != "review" || b.offset != 7 {
		t.Fatalf("poll %v %d", err, receipts)
	}
	next, err := newBot(h, token, code)
	if err != nil || next.owner != "15" {
		t.Fatal("lost pairing")
	}
}
