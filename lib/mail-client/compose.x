; # x-mail -- a mail client on x-lang
;
; ## lib/mail-client/compose.x -- a message being written
;
; @author [Jon Ruttan](jonruttan@gmail.com)
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)
;
; A form: the To, Cc, Bcc and Subject lines over the message's text.  One of
; the five has the keys.  A line takes what is typed; the text is scrolled
; here and edited by whoever asks for it, the form answering 'edit.
;
; The form writes the message it stands for and reads one back, so a draft is
; a message like any other.  Fields it has no line for are kept as they were.
; A Date and a Message-ID are not written: they are made when the message
; goes.
(module mail-client/compose)

(import x/core/doors int+ int- int< int=)
(import x/tui/style)
(import x/tui/screen)
(import x/tui/page)
(import x/tui/window)
(import editor/line)
(import mail/message)
(import mail/mime)

(def %names (list "To" "Cc" "Bcc" "Subject"))
(def %labels (list "To:      " "Cc:      " "Bcc:     " "Subject: "))
(def %text-at 4)

; The rows over the text: the four lines and the rule.
(def %head 5)

(def %max (fn (_ a b) (if (int< a b) b a)))
(def %min (fn (_ a b) (if (int< a b) a b)))

(def %dim (Style make (lit (dim)) () ()))
(def %bold (Style make (lit (bold)) () ()))
(def %reverse (Style make (lit (reverse)) () ()))

; --- Addresses ---

(def %ascii? (fn (_ text) (Str8 =? text (Message encode-words text))))

; NAME as a display name: in quotes where a character of it would be read as
; part of the list (RFC 5322 3.2.3).
(def %display
  (fn (_ name)
    (if (List any? (fn (_ ch) (not (null? (Str8 index-of ch name))))
                   (list "," ";" ":" "<" ">" "@" "(" ")" "[" "]" "\\" "\"" "."))
      (Str8 append "\"" (Str8 replace "\"" "\\\"" (Str8 replace "\\" "\\\\" name)) "\"")
      name)))

; PEOPLE, (NAME . ADDRESS) pairs, as an address list, each name as NAMED makes
; it.
(def %listed
  (fn (_ people named)
    (Str8 join ", "
      (List map
        (fn (_ a) (if (str=? (first a) "") (rest a) (Str8 append (named (first a)) " <" (rest a) ">")))
        people))))

; Address list TEXT with each display name as NAMED makes it.
(def %renamed (fn (_ text named) (%listed (Message addresses text) named)))

; PEOPLE, (NAME . ADDRESS) pairs, as a field's value: only the display names
; are encoded, since an address in an encoded word is none.
(def compose-addresses
  (fn (_ people)
    (%listed people (fn (_ n) (if (%ascii? n) (%display n) (Message encode-words n))))))

; An address list as typed, as a field's value.
(def %list->field
  (fn (_ text) (if (%ascii? text) text (compose-addresses (Message addresses text)))))

; A field's address list as it is edited.
(def %field->list
  (fn (_ value)
    (if (null? (Str8 index-of "=?" value)) value
      (%renamed value (fn (_ n) (%display (Message decode-words n)))))))

; --- Reading a message ---

(def %own? (fn (_ name names) (List any? (fn (_ n) (Str8 ci=? n name)) names)))

; Fields written anew each time, so not kept from the message read.
(def %remade (list "Date" "Message-ID" "MIME-Version" "Content-Type" "Content-Transfer-Encoding"))

; Whether the form can hold all of M: one plain text, in UTF-8 or ASCII.
(def %plain?
  (fn (_ m)
    (def charset (Mime param m "charset"))
    (match
      ((not (str=? (Mime type m) "text/plain")) #f)
      ((not (null? (Mime filename m))) #f)
      ((null? charset) #t)
      (#t (%own? charset (list "utf-8" "us-ascii"))))))

(def %value
  (fn (_ m name)
    (def v (Str8 join ", " (Message values m name)))
    (if (str=? name "Subject") (Message decode-words v) (%field->list v))))

(def-class Compose ()
  (doc "A message being written: its To, Cc, Bcc and Subject lines over its text, as a tab of the client."
    (note "key! answers what the client is to do: 'edit the text, 'send, keep a 'draft, 'close, or nil.")
    (example "(let ((f (Compose make \"Subject: hi\\n\\nyes\\n\" 40))) (list (f subject) (f body) (f changed?)))" "(\"hi\" \"yes\\n\" #f)")
    (see key!) (see text) (see draw!))

  lines    ; the four Lines, in %names' order
  others   ; the fields it has no line for, (NAME . VALUE) pairs
  body     ; the text, its lines ended with newlines
  at       ; what has the keys: a line's index, or %text-at
  window   ; the window the text is scrolled in
  cols     ; the columns it is laid out to
  saved    ; the message as it was made or kept last
  draft    ; its entry in Drafts, or nil
  answers  ; what the client knows the message it replies to by, or nil

  (static
    (method editable? (self (param text STRING "A message"))
      (doc "Whether a form can hold all of the message: one plain text in UTF-8 or ASCII, with no other part."
        (returns BOOL "True when it can")
        (example "(list (Compose editable? \"To: a@b\\n\\nhi\\n\") (Compose editable? \"Content-Type: text/html\\n\\nhi\\n\"))" "(#t #f)"))
      (%plain? (Message parse text)))

    (method make (self (param text STRING "The message to start from; \"\" for a new one")
                       (param cols INTEGER "The columns it is drawn on"))
      (doc "A form holding the message, nothing changed yet, the keys on its To line."
        (returns Compose "New form")
        (example "(let ((f (Compose make \"To: a@b\\n\\nhi\\n\" 40))) (list (f body) (f typing?)))" "(\"hi\\n\" #t)"))
      (def m (Message parse text))
      (def body (Str8 replace "\r" "" (Mime decode m)))
      (def f
        (new-from self
          (list 'lines (List map (fn (_ n) (Line make 'compose (%value m n) ())) %names)
                'others (List filter (fn (_ p) (not (%own? (first p) (List append %names %remade)))) (Message fields m))
                'body body 'at 0 'cols cols 'saved "" 'draft () 'answers ()
                'window (Window make "" (Page text body cols)))))
      (f kept! ())
      f))

  (method window (self)
    (doc "The window its text is scrolled in, which is its tab's." (returns VECTOR "A window"))
    (field 'window))

  (method body (self)
    (doc "The message's text." (returns STRING "The text"))
    (field 'body))

  (method draft (self)
    (doc "The entry it has in Drafts, or nil." (returns ANY "An entry or nil"))
    (field 'draft))

  (method answers (self)
    (doc "What answers! was given, or nil." (returns ANY "The message it replies to, or nil"))
    (field 'answers))

  (method answers! (self (param what ANY "What the client knows the message by"))
    (doc "Make it a reply to WHAT, the keys on the text: whom it goes to is filled in."
      (returns ANY "nil")
      (example "(let ((f (Compose make \"To: a@b\\n\\n\" 40))) (f answers! 'm) (list (f answers) (f typing?)))" "('m #f)"))
    (set-field! 'answers what)
    (set-field! 'at %text-at)
    ())

  (method saved (self)
    (doc "The message as it was when it was made or kept last." (returns STRING "The message"))
    (field 'saved))

  (method subject (self)
    (doc "The Subject line." (returns STRING "The subject"))
    ((List ref 3 (field 'lines)) line))

  (method typing? (self)
    (doc "Whether a line has the keys, so that a letter is text."
      (returns BOOL "True on a line")
      (example "((Compose make \"\" 40) typing?)" "#t"))
    (int< (field 'at) %text-at))

  (method text (self)
    (doc "The message as it stands, with no Date or Message-ID. A line left empty is no field."
      (returns STRING "The message"))
    (def part (Mime text (field 'body)))
    (def typed
      (List map
        (fn (_ name l)
          (def v (Str8 trim (l line)))
          (pair name (if (str=? name "Subject") (Message encode-words v) (%list->field v))))
        %names (field 'lines)))
    (Message write
      (Message make
        (List append
          (List filter (fn (_ p) (not (str=? (rest p) ""))) typed)
          (field 'others)
          (list (pair "MIME-Version" "1.0"))
          (Message fields part))
        (Message body part))))

  (method changed? (self)
    (doc "Whether it differs from the message as it was made or kept last."
      (returns BOOL "True when it does")
      (example "(let ((f (Compose make \"\" 40))) (f body! \"hi\\n\") (f changed?))" "#t"))
    (not (Str8 =? (self text) (field 'saved))))

  (method kept! (self (param entry ANY "Its entry in Drafts, or nil"))
    (doc "The message as it stands counted as kept, as ENTRY." (returns ANY "nil"))
    (set-field! 'saved (self text))
    (set-field! 'draft entry)
    (self retitle!))

  (method body! (self (param text STRING "The new text"))
    (doc "Give the message this text. A line end alone, as an editor leaves an empty text, is no text."
      (returns ANY "nil"))
    (set-field! 'body (if (Str8 =? text "\n") "" text))
    (self lay-out!))

  (method resize! (self (param cols INTEGER "Columns"))
    (doc "Lay the text out again COLS wide." (returns ANY "nil"))
    (set-field! 'cols cols)
    (self lay-out!))

  (method lay-out! (self)
    (doc "Lay the text out again, its place kept." (returns ANY "nil"))
    (Window show (field 'window) (Page text (field 'body) (field 'cols)) 1))

  (method retitle! (self)
    (doc "The tab named after the subject." (returns ANY "nil"))
    (def s (Str8 trim (self subject)))
    (Window retitle (field 'window) (if (str=? s "") "New message" s)))

  (method key! (self (param key ANY "A key, as (Term key) decodes it") (param rows INTEGER "The rows it is drawn on"))
    (doc "KEY taken. On a line: text, and Tab, Enter, Up and Down between the lines, Escape to the text. On the text: Enter edits it, s sends, d keeps a draft, x closes, the rest scroll."
      (returns ANY "'edit, 'send, 'draft, 'close or nil")
      (example "(let ((f (Compose make \"\" 40))) (f key! 'escape 20) (f key! \"s\" 20))" "'send"))
    (if (self typing?)
      (do (%line-key! field set-field! key) (self retitle!) ())
      (%text-key! field set-field! key (%max 1 (int- rows %head)))))

  (method draw! (self (param screen VECTOR "A Screen") (param row INTEGER "The first row")
                      (param rows INTEGER "Rows") (param cols INTEGER "Columns"))
    (doc "The lines, the rule and the text drawn on SCREEN from ROW; the rule is bold when the text has the keys."
      (returns ANY "nil"))
    (def at (field 'at))
    (List for-each
      (fn (_ k)
        (def here? (int= k at))
        (Screen fill screen (int+ row k) 0 cols 0)
        ((List ref k (field 'lines)) draw! screen (int+ row k) 0 cols (List ref k %labels)
          (if here? %bold %dim) () (if here? %reverse 0)))
      (List range 0 %text-at))
    (Screen put screen (int+ row %text-at) 0 (Str8 repeat cols "─") (if (self typing?) %dim %bold))
    (Window draw (field 'window) screen (int+ row %head) (%max 1 (int- rows %head)))
    ()))

; --- Keys ---

(def %is? (fn (_ key names) (List any? (fn (_ n) (if (str? n) (if (str? key) (str=? key n) #f) (eq? key n))) names)))

; On a line.  The line's own search walks a history, and there is none here.
(def %line-key!
  (fn (_ get put key)
    (def at (get 'at))
    (match
      ((%is? key (list 'escape)) (put 'at %text-at))
      ((%is? key (list 'enter 'complete 'down)) (put 'at (int+ at 1)))
      ((%is? key (list 'up)) (put 'at (%max 0 (int- at 1))))
      ((%is? key (list 'search-back 'search-forward 'ctrl-s)) ())
      (#t ((List ref at (get 'lines)) key! key)))))

; On the text, shown on N rows.  Up at its top goes back to the lines.
(def %text-key!
  (fn (_ get put key n)
    (def w (get 'window))
    (match
      ((%is? key (list 'enter)) 'edit)
      ((%is? key (list "s")) 'send)
      ((%is? key (list "d")) 'draft)
      ((%is? key (list "x")) 'close)
      ((%is? key (list 'complete)) (do (put 'at 0) ()))
      ((if (%is? key (list 'up)) (int= (Window top w) 0) #f) (do (put 'at 3) ()))
      ((%is? key (list "j" 'down)) (do (Window scroll w 1 n) ()))
      ((%is? key (list "k" 'up)) (do (Window scroll w -1 n) ()))
      ((%is? key (list " " 'page-down)) (do (Window scroll w n n) ()))
      ((%is? key (list "b" 'page-up)) (do (Window scroll w (int- 0 n) n) ()))
      ((%is? key (list "g" 'home)) (do (Window go w 0 n) ()))
      ((%is? key (list "G" 'end)) (do (Window go w (Page count (Window page w)) n) ()))
      (#t ()))))

(provide mail-client/compose Compose compose-addresses)
