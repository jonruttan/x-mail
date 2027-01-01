# Writing a message
# @weight 1

mail-client/compose, the form: what each key does, the message it writes and
reads back; then the client with forms in its tabs, a fresh Maildir to a case.
Editing and sending take the terminal, so here the case does the caller's part.

## the form

### the keys: Tab, Enter and the arrows between the lines, Escape to the text, Tab back to To

```x
(import mail-client/compose Compose)
(def f (Compose make "" 40))
(def k (fn (_ key) (f key! key 12)))
(k "a@b") (k 'enter) (k "c@d") (k 'complete) (k 'down) (k "Hi") (k 'up) (k "e@f")
(def typing (f typing?))
(k 'escape)
(list typing (f typing?) (f subject) (Str8 split "\r\n" (f text)))
```
---
    (#t #f "Hi" ("To: a@b" "Cc: c@d" "Bcc: e@f" "Subject: Hi" "MIME-Version: 1.0" "Content-Type: text/plain; charset=utf-8" "Content-Transfer-Encoding: 7bit" "" ""))

### on the text, a letter is a command; on a line it is text

```x
(import mail-client/compose Compose)
(def f (Compose make "" 40))
(def line (List map (fn (_ key) (f key! key 12)) (list "s" "d" "x")))
(f key! 'escape 12)
(list (List all? null? line) (List map (fn (_ key) (f key! key 12)) (list 'enter "s" "d" "x" "q")))
```
---
    (#t ('edit 'send 'draft 'close ()))

### Backspace on an empty line and a search key leave the line as it is

```x
(import mail-client/compose Compose)
(def f (Compose make "" 40))
(f key! 'backspace 12)
(f key! 'search-back 12)
(f key! "a@b" 12)
(list (f typing?) (first (Str8 split "\r\n" (f text))))
```
---
    (#t "To: a@b")

### Up on the text scrolls it, and at its top goes to the Subject line

```x
(import mail-client/compose Compose)
(import x/tui/window)
(def f (Compose make "To: a@b\n\n1\n2\n3\n4\n5\n6\n" 40))
(f key! 'escape 8)
(f key! 'down 8)
(def down (Window top (f window)))
(f key! 'up 8)
(def up (list (Window top (f window)) (f typing?)))
(f key! 'up 8)
(f key! "S" 8)
(list down up (f subject))
```
---
    (1 (0 #f) "S")

### names outside ASCII are encoded and the addresses are not; read back, they are as typed

```x
(import mail-client/compose Compose)
(import mail/message)
(def f (Compose make "" 40))
(List for-each (fn (_ key) (f key! key 12)) (list "\"Lee, Zoë\" <zoe@ex.org>, bo@x.org" 'up 'down 'down 'down "Café"))
(f body! "Olé\n")
(def m (Message parse (f text)))
(def to (Message field m "To"))
(def g (Compose make (f text) 40))
(list (Str8 ends? " <zoe@ex.org>, bo@x.org" to) (Str8 starts? "=?UTF-8?B?" (Str8 append "=?UTF-8" (Str8 sub 7 3 to)))
      (Message field m "Content-Transfer-Encoding")
      (g subject) (g body) (g changed?) (Str8 =? (g text) (f text)))
```
---
    (#t #t "quoted-printable" "Café" "Olé\n" #f #t)

### fields the form has no line for are kept; a Date and a Message-ID are not

```x
(import mail-client/compose Compose)
(import mail/message)
(def f (Compose make "To: a@b\nDate: Mon, 1 Jan 2024 00:00:00 +0000\nMessage-ID: <x@y>\nIn-Reply-To: <p@q>\nReply-To: r@s\n\nhi\n" 40))
(List map first (Message fields (Message parse (f text))))
```
---
    ("To" "In-Reply-To" "Reply-To" "MIME-Version" "Content-Type" "Content-Transfer-Encoding")

### an editor's empty text, a line end alone, is no change

```x
(import mail-client/compose Compose)
(def f (Compose make "" 40))
(f body! "\n")
(def same (f changed?))
(f body! "x\n")
(def other (f changed?))
(f kept! ())
(list same other (f changed?))
```
---
    (#f #t #f)

### a form holds one plain text in UTF-8 or ASCII, and nothing else

```x
(import mail-client/compose Compose)
(List map (fn (_ type) (Compose editable? (Str8 append "To: a@b\n" type "\nhi\n")))
  (list "" "Content-Type: text/plain; charset=UTF-8\n" "Content-Type: text/plain; charset=iso-8859-1\n"
        "Content-Type: text/html\n" "Content-Type: multipart/mixed; boundary=b\n"))
```
---
    (#t #t #f #f #f)

## in the client

### c opens a form in a tab named after its subject

```x
(def root (spec-maildir))
(def c (spec-client 12 50 root 1795633500 (list "c" "bo@x.org" 'complete 'complete 'complete "Lunch" 'escape)))
(client-edited! c "Noon?\n")
(def r (spec-screen c 12 50))
(spec-rm root)
(write r)
```
---
    (" 1 INBOX                  2 Lunch" "To:      bo@x.org" "Cc:" "Bcc:" "Subject: Lunch" "──────────────────────────────────────────────────" "Noon?" "" "" "" "" "Enter: write   s: send   d: keep a draft   x: clo")

### Enter on the text leaves the editing to the caller, once; a window too small says so

```x
(def root (spec-maildir))
(def c (spec-client 12 50 root 1795633500 (list "c" 'escape 'enter)))
(def asked (list (client-task! c) (client-task! c) (client-edit-rect c) (client-body c)))
(client-resize! c 7 50)
(client-key! c 'enter)
(def small (list (client-task! c) (client-message c)))
(spec-rm root)
(list asked small)
```
---
    (('edit () (6 0 6 50) "") (() "the window is too small to edit in"))

### editing given up leaves the text as it was

```x
(def root (spec-maildir))
(def c (spec-client 12 50 root 1795633500 (list "c" 'escape)))
(client-edited! c "one\n")
(client-edited! c ())
(def r (client-body c))
(spec-rm root)
r
```
---
    "one\n"

### d keeps one draft, the new in place of the old; Enter on it opens it again, and once

```x
(import mail/maildir)
(import mail/message)
(def root (spec-maildir))
(def c (spec-client 12 50 root 1795633500 (list "c" "bo@x.org" 'escape "d")))
(def first-said (client-message c))
(client-edited! c "more\n")
(client-key! c "d")
(def kept (Maildir messages root (list "Drafts")))
(def flags (Maildir flags (first kept)))
(List for-each (fn (_ k) (client-key! c k)) (list "x" 'complete 'complete "j" 'enter 'enter))
(def body (client-body c))
(List for-each (fn (_ k) (client-key! c k)) (list 'escape "1" 'enter))
(def bar (first (spec-screen c 12 50)))
(spec-rm root)
(list first-said (List length kept) flags body bar)
```
---
    ("kept in Drafts" 1 ('draft 'seen) "more\n" " 1 Drafts                 2 New message")

### a draft the form cannot hold is shown, and not changed

```x
(import mail/maildir)
(def root (spec-maildir))
(spec-put root (list "Drafts") "1795500000.1.h" "DS" "To: a@b\r\nSubject: Page\r\nContent-Type: text/html\r\n\r\n<p>hi</p>\r\n")
(def c (spec-client 12 60 root 1795633500 (list 'complete 'complete "j" 'enter 'enter)))
(def r (list (client-message c) (first (spec-screen c 12 60)) (List length (Maildir messages root (list "Drafts")))))
(spec-rm root)
r
```
---
    ("only shown: this draft is more than plain text" " 1 Drafts                      2 Page" 1)

### x and q ask before a message not kept is lost; any key but y goes on

```x
(def root (spec-maildir))
(def c (spec-client 12 50 root 1795633500 (list "c" "bo@x.org" 'escape "x")))
(def row (fn (_) (List ref 11 (spec-screen c 12 50))))
(def closing (row))
(client-key! c "n")
(client-key! c "q")
(def quitting (row))
(client-key! c 'escape)
(def still (list (client-quit? c) (client-body c)))
(client-key! c "x")
(client-key! c "y")
(def bar (first (spec-screen c 12 50)))
(client-key! c "q")
(def r (list closing quitting still bar (client-quit? c)))
(spec-rm root)
r
```
---
    ("Close without keeping it? y/n" "Quit and lose 1 unsent message? y/n" (#f "") " 1 INBOX" #t)

### Ctrl-C asks too, from a line

```x
(def root (spec-maildir))
(def c (spec-client 12 50 root 1795633500 (list "c" "q" 'interrupt)))
(def before (client-quit? c))
(client-key! c "y")
(def r (list before (client-quit? c)))
(spec-rm root)
r
```
---
    (#f #t)

### s counts each recipient once, and sends nothing without a y

```x
(def root (spec-maildir))
(def c (spec-client 12 50 root 1795633500 (list "c" 'escape "s")))
(def nobody (client-message c))
(List for-each (fn (_ k) (client-key! c k)) (list 'complete "bo@x.org, cy@y.org" 'enter "bo@x.org" 'escape "s"))
(def asked (List ref 11 (spec-screen c 12 50)))
(client-key! c "n")
(def no (client-task! c))
(client-key! c "s")
(client-key! c "y")
(def r (list nobody asked no (client-task! c)))
(spec-rm root)
r
```
---
    ("nobody to send it to: fill in To, Cc or Bcc" "Send to 2 people? y/n" () 'send)

### a message sent closes its form, leaves a copy in Sent and takes its draft; the refused are named

```x
(import mail/maildir)
(def root (spec-maildir))
(def c (spec-client 12 50 root 1795633500 (list "c" "bo@x.org" 'escape "d")))
(client-sent! c (list (list "cy@y.org" 550 "no such user")) (client-text c))
(def r (list (client-message c) (first (spec-screen c 12 50))
             (List length (Maildir messages root (list "Drafts"))) (List length (Maildir messages root (list "Sent")))))
(spec-rm root)
r
```
---
    ("sent, but refused: cy@y.org (550 no such user)" " 1 INBOX" 0 1)

### where no copy can be kept the draft stays, and it is still said to be sent

```x
(import mail/maildir)
(import x/sys/file)
(def root (spec-maildir))
(def c (spec-client 12 50 root 1795633500 (list "c" "bo@x.org" 'escape "d")))
(File write-all (Str8 append root "/.Sent") "in the way")
(client-sent! c () (client-text c))
(def r (list (Str8 starts? "sent; no copy kept in Sent: " (client-message c)) (List length (Maildir messages root (list "Drafts")))))
(spec-rm root)
r
```
---
    (#t 1)

### what was not kept goes to Drafts when the client is to end with nobody to ask

```x
(import mail/maildir)
(def root (spec-maildir))
(def c (spec-client 12 50 root 1795633500 (list "c" "a@b" 'escape "1" "c" "1" "c" "c@d")))
(client-keep! c)
(def r (List length (Maildir messages root (list "Drafts"))))
(spec-rm root)
r
```
---
    2

## sending

### a login with no password-command is asked for on the terminal

```x
(import mail-client/send send-settings send-asks?)
(import x/codec/xon)
(List map (fn (_ text) (send-asks? (send-settings (Xon parse text))))
  (list "(smtp (host \"h\") (user \"ann\"))" "(smtp (host \"h\") (user \"ann\") (password-command \"c\"))" "(smtp (host \"h\"))"))
```
---
    (#t #f #f)
