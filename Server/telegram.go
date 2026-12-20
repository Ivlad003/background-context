package main

import (
	"bytes"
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
)

// One dedicated bot per inbox. A saved owner takes precedence over subsequent
// invitations. An explicit pair of environment IDs overrides the saved owner.
type bot struct {
	mu     sync.Mutex
	hub    *Hub
	owner  string
	code   string
	token  string
	offset int64
	client *http.Client
}

var botKey = regexp.MustCompile("^[0-9]+:[a-zA-Z0-9_-]{20,}$")
var ownerKey = regexp.MustCompile("^[1-9][0-9]{0,17}$")
var unavailable = errors.New("telegram unavailable")

func newBot(h *Hub, token, code string) (*bot, error) {
	if !botKey.MatchString(token) {
		return nil, errors.New("invalid BC_TELEGRAM_BOT_TOKEN")
	}
	b := &bot{hub: h, token: token, code: code, client: &http.Client{Timeout: 40 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}}
	if h.chat != "" && h.user != "" {
		return b, nil
	}
	if h.chat != "" || h.user != "" {
		return nil, errors.New("supply both BC_CHAT_ID and BC_USER_ID or leave both blank")
	}
	owner, err := os.ReadFile(b.filename())
	if err == nil && ownerKey.Match(owner) {
		b.owner = string(owner)
		return b, nil
	}
	if !errors.Is(err, os.ErrNotExist) || len(code) < 24 || !key.MatchString(code) || code == h.token || code == h.plaud || code == h.telegram {
		return nil, errors.New("invalid owner or BC_TELEGRAM_PAIR_CODE")
	}
	return b, nil
}
func (b *bot) filename() string { return filepath.Join(filepath.Dir(b.hub.file), "telegram-owner") }
func (b *bot) call(method string, in object, out any) error {
	data, _ := json.Marshal(in)
	res, err := b.client.Post("https://api.telegram.org/bot"+b.token+"/"+method, "application/json", bytes.NewReader(data))
	if err != nil {
		return unavailable
	}
	defer res.Body.Close()
	if res.StatusCode != 200 {
		return fmt.Errorf("telegram status %d", res.StatusCode)
	}
	return json.NewDecoder(io.LimitReader(res.Body, 4<<20)).Decode(out)
}
func (b *bot) accept(u Update) (string, error) {
	h := b.hub
	m := u.Message
	if u.ID <= 0 || m.ID <= 0 || m.From.Bot || m.From.ID <= 0 || m.Chat.ID == 0 {
		return "", nil
	}
	if h.user == "" {
		if m.Chat.ID != m.From.ID || m.Chat.Kind != "private" {
			return "", nil
		}
		id := strconv.FormatInt(m.From.ID, 10)
		if b.owner == "" {
			if !present("/start "+b.code, strings.TrimSpace(m.Text)) {
				return "", nil
			}
			f, err := os.OpenFile(b.filename(), os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
			if err != nil {
				return "", unavailable
			}
			_, err = f.WriteString(id)
			if err == nil {
				err = f.Sync()
			}
			if e := f.Close(); err != nil || e != nil {
				return "", unavailable
			}
			b.owner = id
			return "Чат підключено. Надішліть /task @codex і текст завдання.", nil
		}
		if id != b.owner {
			return "", nil
		}
	} else if !h.allowed(m) {
		return "", nil
	}
	if strings.TrimSpace(m.Text) == "/start" || strings.TrimSpace(m.Text) == "/help" {
		return "Надішліть /task @codex Перевірити PR 51. Далі відкрийте Задачі → Отримати на Mac.", nil
	}
	ids, err := h.enqueue(u)
	if err == bad {
		return "Перевірте текст команди. Приклад — /task @codex Перевірити PR 51", nil
	}
	if err != nil {
		return "", unavailable
	}
	if len(ids) == 0 {
		return "", nil
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	return fmt.Sprintf("Чернетка №%d у %s. На Mac виберіть Задачі → Отримати.", ids[0], h.data.Project), nil
}
func (b *bot) poll() error {
	b.mu.Lock()
	defer b.mu.Unlock()
	var reply struct {
		OK     bool
		Result []Update
	}
	err := b.call("getUpdates", object{"allowed_updates": []string{"message"}, "timeout": 25, "offset": b.offset, "limit": 20}, &reply)
	if err != nil {
		return err
	}
	if !reply.OK {
		return unavailable
	}
	for _, u := range reply.Result {
		answer, err := b.accept(u)
		if err != nil {
			return err
		}
		b.offset = u.ID + 1
		if answer != "" {
			if err := b.call("sendMessage", object{"chat_id": u.Message.Chat.ID, "text": answer}, new(any)); err != nil {
				log.Print("Telegram receipt unavailable")
			}
		}
	}
	return nil
}
func (b *bot) run() {
	for {
		if err := b.poll(); err != nil {
			log.Printf("Telegram retry in 30s (%v)", err)
			time.Sleep(30 * time.Second)
		}
	}
}
