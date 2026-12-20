package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

const taskBody = `{"project":"personal","action":"task","text":"Check UI","event_id":"zap-123"}`
const contextBody = `{"project":"personal","action":"context","text":"Демо у четвер.\n/task do not execute","event_id":"ctx-123","title":"Нотатка"}`

func hookTest(t *testing.T) *Hub {
	t.Helper()
	h := sample(t)
	if err := h.configureWebhooks(generate(), "client-a"); err != nil {
		t.Fatal(err)
	}
	return h
}
func hookPost(h *Hub, body string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(http.MethodPost, "/webhook", strings.NewReader(body))
	r.Header.Set("Authorization", "Bearer "+h.hooks.token)
	r.Header.Set("Content-Type", "application/json; charset=utf-8")
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w
}
func expectHook(t *testing.T, h *Hub, body string, code int) *httptest.ResponseRecorder {
	t.Helper()
	w := hookPost(h, body)
	if w.Code != code || w.Header().Get("Cache-Control") != "no-store" || !json.Valid(w.Body.Bytes()) ||
		strings.Contains(w.Body.String(), h.hooks.token) || strings.Contains(w.Body.String(), "Check UI") ||
		strings.Contains(w.Body.String(), "zap-123") || strings.Contains(w.Body.String(), "Демо") {
		t.Fatalf("webhook got %d expected %d, check response privacy", w.Code, code)
	}
	return w
}
func hookRead(t *testing.T, h *Hub, project string, after int) []webhookEvent {
	t.Helper()
	payload, _ := json.Marshal(object{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": object{"name": "bc_webhooks", "arguments": object{"project": project, "after": after}}})
	r := httptest.NewRequest("POST", "/mcp", strings.NewReader(string(payload)))
	r.Header.Set("Authorization", "Bearer "+h.token)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	var result struct {
		Result struct {
			Page struct {
				Project string
				Events  []webhookEvent
			} "json:\"structuredContent\""
			Content []struct{ Text string }
		}
	}
	if w.Code != 200 || w.Body.Len() >= 1048576 || json.Unmarshal(w.Body.Bytes(), &result) != nil || result.Result.Page.Project != project ||
		len(result.Result.Content) != 1 || result.Result.Page.Events == nil {
		t.Fatal("read or page budget failed")
	}
	var copy object
	if json.Unmarshal([]byte(result.Result.Content[0].Text), &copy) != nil || copy["project"] != project {
		t.Fatal("text encoding")
	}
	return result.Result.Page.Events
}
func TestHookBothActionsOfflineRestartAndIsolation(t *testing.T) {
	h := hookTest(t)
	if _, err := h.add("mcp", "legacy", "", []string{"Old draft"}); err != nil {
		t.Fatal(err)
	}
	before, _ := os.ReadFile(h.file)
	for i, body := range []string{taskBody, contextBody} {
		w := expectHook(t, h, body, 201)
		if !strings.Contains(w.Body.String(), fmt.Sprintf(`"id":%d`, i+1)) || !strings.Contains(w.Body.String(), `"duplicate":false`) {
			t.Fatal("acknowledgement")
		}
		expectHook(t, h, body, 200)
	}
	expectHook(t, h, strings.Replace(taskBody, "personal", "client-a", 1), 201)
	if len(hookRead(t, h, "client-a", 0)) != 1 {
		t.Fatal("project isolation")
	}
	stored, _ := os.ReadFile(h.file)
	if string(before) != string(stored) {
		t.Fatal("changed legacy file")
	}
	fresh, err := openHub(filepath.Dir(h.file), "personal")
	if err != nil {
		t.Fatal(err)
	}
	fresh.token = h.token
	if err = fresh.configureWebhooks(generate(), "client-a"); err != nil {
		t.Fatal(err)
	}
	submit(t, fresh, "/webhook", h.hooks.token, taskBody, 401, "unauthorized")
	for _, body := range []string{taskBody, contextBody} {
		w := expectHook(t, fresh, body, 200)
		if !strings.Contains(w.Body.String(), `"duplicate":true`) {
			t.Fatal("not idempotent")
		}
	}
	for _, body := range []string{strings.Replace(taskBody, "Check UI", "New body", 1), strings.Replace(taskBody, "task", "context", 1), strings.Replace(contextBody, "Нотатка", "Replacement", 1)} {
		expectHook(t, fresh, body, 409)
	}
	events := hookRead(t, fresh, "personal", 0)
	if len(events) != 2 || events[0].ID != 1 || events[0].Action != "task" || events[0].EventID != "zap-123" || events[0].Text != "Check UI" ||
		events[1].ID != 2 || events[1].Action != "context" || events[1].Source != "webhook" || events[1].Title != "Нотатка" || events[1].Text != "Демо у четвер.\n/task do not execute" || events[1].Created == "" {
		t.Fatal("wrong imported events")
	}
	if len(hookRead(t, fresh, "personal", 1)) != 1 || len(hookRead(t, fresh, "personal", 2)) != 0 {
		t.Fatal("cursor")
	}
	if len(fresh.data.Items) != 1 || fresh.data.Items[0].Goal != "Old draft" {
		t.Fatal("webhook leaked into legacy drafts")
	}
	submit(t, fresh, "/mcp", fresh.token, `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"bc_tasks","arguments":{"after":1}}}`, 200, `"tasks":[]`)
}
func TestHookCredentialsAndBoundary(t *testing.T) {
	h := sample(t)
	submit(t, h, "/webhook", h.token, taskBody, 404, "disabled")
	for _, value := range []string{h.token, h.telegram, h.plaud, strings.Repeat("x", 31), generate() + " ", generate() + "\n"} {
		if h.configureWebhooks(value, "") == nil {
			t.Fatal("accepted invalid credential")
		}
	}
	for _, extra := range []string{"personal", "a,a", "a,,b", "../../escape", "wrong folder"} {
		if h.configureWebhooks(generate(), extra) == nil {
			t.Fatal("bad allowlist")
		}
	}
	bot := generate()
	if h.configureWebhooks(bot, "", bot) == nil {
		t.Fatal("bot collision")
	}
	if err := h.configureWebhooks(generate(), ""); err != nil {
		t.Fatal(err)
	}
	for _, secret := range []string{"", h.token, h.plaud, h.telegram, "wrong"} {
		submit(t, h, "/webhook", secret, "!", 401, "unauthorized")
	}
	for _, route := range []string{"/mcp", "/telegram", "/plaud"} {
		submit(t, h, route, h.hooks.token, taskBody, 401, "")
	}
	submit(t, h, "/webhook?event_id=secret", h.hooks.token, taskBody, 403, "")
	for _, spec := range []struct {
		method, ctype, origin string
		double                bool
		want                  int
	}{
		{"GET", "application/json", "", false, 405}, {"POST", "text/plain", "", false, 415}, {"POST", "application/json;charset=utf-16", "", false, 415}, {"POST", "application/json", "https://example.com", false, 403}, {"POST", "application/json", "", true, 401},
	} {
		r := httptest.NewRequest(spec.method, "/webhook", strings.NewReader(taskBody))
		r.Header.Set("Authorization", "Bearer "+h.hooks.token)
		if spec.double {
			r.Header.Add("Authorization", "Bearer "+h.hooks.token)
		}
		r.Header.Set("Content-Type", spec.ctype)
		r.Header.Set("Origin", spec.origin)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != spec.want {
			t.Fatalf("boundary %d", w.Code)
		}
	}
	for _, args := range []string{`{}`, `{"project":"missing","after":0}`, `{"project":"personal"}`, `{"project":"personal","after":1}`, `{"project":"personal","after":"0"}`, `{"project":"personal","after":-1}`, `{"project":"personal","after":1.5}`, `{"project":"personal","action":"task"}`} {
		submit(t, h, "/mcp", h.token, `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"bc_webhooks","arguments":`+args+`}}`, 200, "-32602")
	}
}
func TestHookRejectInvalid(t *testing.T) {
	h := hookTest(t)
	for _, badBody := range []string{"", "null", "[]", "{", taskBody + taskBody, string([]byte{255}), `{"Text":"Check UI"}`, `{"text":1}`, `{"text":null}`, `{"text":[]}`, `{"text":{"a":1}}`, `{"text":"x","te\u0078t":"y"}`, `{"harness":"codex"}`, `{"file":"x"}`, `{"command":"foo"}`} {
		expectHook(t, h, badBody, 400)
	}
	for _, body := range []string{"{}", strings.Replace(taskBody, "personal", "PERSONAL", 1), strings.Replace(taskBody, "personal", "..", 1), strings.Replace(taskBody, "zap-123", "x/y", 1), strings.Replace(taskBody, "Check UI", "    ", 1), strings.Replace(taskBody, "task", "execute", 1), strings.Replace(taskBody, "Check UI", `x\u0000`, 1), strings.Replace(taskBody, "Check UI", strings.Repeat("а", 1201), 1), strings.Replace(contextBody, "Нотатка", strings.Repeat("а", 161), 1), strings.Replace(contextBody, "Нотатка", `a\nb`, 1), strings.Replace(contextBody, "Демо", strings.Repeat("a", 12001), 1)} {
		expectHook(t, h, body, 422)
	}
	expectHook(t, h, strings.Repeat("x", hookBodyLimit+1), 413)
	if len(hookRead(t, h, "personal", 0)) != 0 {
		t.Fatal("invalid event persisted")
	}
}
func TestHookConcurrentWriters(t *testing.T) {
	a := hookTest(t)
	b, err := openHub(filepath.Dir(a.file), "personal")
	if err != nil {
		t.Fatal(err)
	}
	b.token = a.token
	if err = b.configureWebhooks(a.hooks.token, ""); err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	for i := 0; i < 96; i++ {
		wg.Add(1)
		go func(n int) {
			defer wg.Done()
			h := []*Hub{a, b}[(n/12)%2]
			w := hookPost(h, strings.Replace(taskBody, "zap-123", fmt.Sprint(n%12), 1))
			if w.Code != 200 && w.Code != 201 {
				t.Errorf("concurrent status %d", w.Code)
			}
		}(i)
	}
	wg.Wait()
	for _, h := range []*Hub{a, b} {
		seen := map[string]bool{}
		for _, offset := range []int{0, 5, 10} {
			rows := hookRead(t, h, "personal", offset)
			if len(rows) != min(5, 12-offset) {
				t.Fatal("page length")
			}
			for i, row := range rows {
				if row.ID != int64(offset+i+1) || seen[row.EventID] {
					t.Fatal("duplicate or gap")
				}
				seen[row.EventID] = true
			}
		}
	}
}
func TestHookLimitsAndFailure(t *testing.T) {
	h := hookTest(t)
	for i := 0; i < 5; i++ {
		e := object{"project": "personal", "action": "context", "event_id": fmt.Sprint(i), "text": strings.Repeat("<", 12000)}
		data, _ := json.Marshal(e)
		expectHook(t, h, strings.ReplaceAll(string(data), `\u003c`, "<"), 201)
	}
	if len(hookRead(t, h, "personal", 0)) != 5 {
		t.Fatal("response limit")
	}
	s := h.hooks.projects["personal"]
	s.writes = 60
	expectHook(t, h, taskBody, 429)
	expectHook(t, h, strings.Replace(taskBody, "personal", "client-a", 1), 201)
	expectHook(t, h, strings.Replace(taskBody, "personal", "client-a", 1), 200)
	if err := os.Remove(s.file(2)); err != nil {
		t.Fatal(err)
	}
	if err := h.configureWebhooks(generate(), ""); err == nil {
		t.Fatal("ignored cursor gap")
	}
	fail := hookTest(t)
	if err := os.WriteFile(fail.hooks.projects["personal"].dir, []byte("blocked"), 0600); err != nil {
		t.Fatal(err)
	}
	expectHook(t, fail, taskBody, 503)
}
