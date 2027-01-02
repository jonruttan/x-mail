; # x-mail -- a mail client on x-lang
;
; ## lib/mail-client/cli.x -- the command line, and the terminal
;
; @author [Jon Ruttan](jonruttan@gmail.com)
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)
;
;   x -l mail-client -- [MAILDIR]
;   x -l mail-client -- --send [FILE]
;
; The Maildir is the operand, else $MAILDIR, else ~/Maildir.  One that is
; not a Maildir (no cur, new and tmp in it) is reported, and nothing is made.
; The client takes the terminal: raw, on the alternate screen, the cursor
; hidden, given back as it was on the way out.  The size is asked again
; whenever no key comes for a quarter of a second.
;
; With --send, the operand is the message's file, else the message is read
; from standard input, and the Maildir is $MAILDIR, else ~/Maildir.  The
; message goes as mail-client/send has it, the settings from --config, else
; ~/.config/mail-client/config.xon.  Nothing is printed when every
; recipient was taken.  A recipient refused is named, the copy still kept,
; and the status is 1; a failure says what the server answered, keeps
; nothing, and the status is 1.
(module mail-client/cli)

(import x/core/doors int< str-make)
(import x/type/vector)
(import x/sys/posix)
(import x/sys/gc)
(import x/sys/file)
(import x/sys/opts)
(import x/repl/term)
(import x/type/assoc)
(import x/tui/screen)
(import editor/vi/editor Vi)
(import mail-client/client client-make client-key! client-resize! client-draw! client-quit? client-repaint?
  client-task! client-edit-rect client-body client-text client-edited! client-sent! client-say! client-keep! client-mine!)
(import mail-client/send send-config-path send-config send-asks? send-go! send!)

(def client-version "0.1.0")

(def client-options
  (Opts declare "x -l mail-client --" "[OPTIONS] [MAILDIR]  |  --send [FILE]"
    "A mail client on a Maildir: the folders, the messages, the message.\nThe Maildir is MAILDIR, else $MAILDIR, else ~/Maildir.  In the client, ? shows the keys.\nWith --send, the message in FILE, else on standard input, goes to the server the settings name, and a copy to the Maildir's Sent folder."
    (list (Opts flag "--send" "Send a message, and keep a copy in Sent")
          (Opts arg "--config" "FILE" "The settings (~/.config/mail-client/config.xon)")
          (Opts flag "-V" "--version" "Print the version and exit")
          (Opts flag "-h" "--help" "Print this help and exit"))
    (pair (lit help) #f)))

(def %say (fn (_ fd text) (Sys fd-write fd text)))

(def %env (fn (_ name) (guard (_ ()) (let ((v (Sys getenv name))) (if (if (str? v) (not (str=? v "")) #f) v ())))))

; The Maildir to open: OPERANDS' first, else $MAILDIR, else ~/Maildir.
(def client-root
  (fn (_ operands)
    (match
      ((not (null? operands)) (first operands))
      ((not (null? (%env "MAILDIR"))) (%env "MAILDIR"))
      ((not (null? (%env "HOME"))) (Str8 append (%env "HOME") "/Maildir"))
      (#t "Maildir"))))

(def %dir? (fn (_ path) (eq? (guard (_ ()) (File type path)) (lit dir))))

; Whether PATH is a Maildir: a directory with cur, new and tmp in it.
(def client-maildir?
  (fn (_ path) (List all? (fn (_ d) (%dir? (Str8 append path "/" d))) (list "" "cur" "new" "tmp"))))

(def %err-text (fn (_ e) (match ((Err err? e) (Err text e)) ((str? e) e) (#t "error"))))

; --- the terminal ---

; A byte reader over standard input, as (Term key) takes one, its bytes
; read 64 at a time: (reader) answers a byte or nil at the end, (reader #t)
; whether bytes read are not yet taken.
(def %reader
  (fn (_)
    (def box (Vector of ()))
    (fn (self . ask)
      (if (null? ask)
        (do (when (null? (Vector ref 0 box)) (Vector set! 0 (Sys fd-read 0 64) box))
            (if (null? (Vector ref 0 box)) ()
              ((fn (_ b) (Vector set! 0 (rest (Vector ref 0 box)) box) b) (first (Vector ref 0 box)))))
        (not (null? (Vector ref 0 box)))))))

(def %esc (fn (_ text) (Str8 append "\x1b" text)))

(def %show!
  (fn (_ c screen)
    (when (client-repaint? c) (Screen repaint screen))
    (client-draw! c screen)
    (Term emit 1 (Screen render screen))))

; Whether READER has a byte, waiting for one up to MS milliseconds.
(def %ready?
  (fn (_ reader ms)
    (if (reader #t) #t (not (null? (Sys poll (list (pair 0 (list (lit in)))) ms))))))

; Whether the terminal's size had changed; the client is then drawn at it.
(def %resized!
  (fn (_ c screen)
    (def size (Term window 0))
    (if (if (= (first size) (Screen cols screen)) (= (rest size) (Screen rows screen)) #f) #f
      (do (Screen resize screen (rest size) (first size))
          (client-resize! c (rest size) (first size))
          (%show! c screen)
          #t))))

; READER for one key: after an Escape with nothing behind it within 50 ms it
; answers nil, which (Term key) takes as the Escape key alone.
(def %one-key
  (fn (_ reader)
    (def last (Vector of 0))
    (fn (_)
      (if (if (= (Vector ref 0 last) 27) (not (%ready? reader 50)) #f) ()
        (let ((b (reader)))
          (do (Vector set! 0 (if (null? b) 0 b) last) b))))))

; The next key, the screen kept the terminal's size while it waits.
(def %key
  (fn (self c screen reader)
    (if (%ready? reader 250) (Term key (%one-key reader))
      (do (%resized! c screen) (self c screen reader)))))

; --- Writing ---

; The next byte for vi, or 'resize when the terminal's size changed.
(def %vi-read
  (fn (_ c screen reader)
    (fn (self)
      (match
        ((%ready? reader 250) (reader))
        ((%resized! c screen) (lit resize))
        (#t (self))))))

; vi's error E as the text it had then, where its input ended; else nil.
(def %text-left
  (fn (_ e)
    (def data (if (Err err? e) (e data) ()))
    (if (pair? data) (let ((p (Assoc find (lit text) data))) (if (null? p) () (rest p))) ())))

; vi on the current form's text, in its place on the screen.
(def %edit!
  (fn (_ c screen reader)
    (Term emit 1 (%esc "[?25h"))
    (guard (e (let ((left (%text-left e)))
                (if (null? left) (client-say! c (%err-text e)) (client-edited! c left))))
      (client-edited! c
        (Vi edit (client-body c)
          (list (pair (lit rect) (fn (_) (client-edit-rect c)))
                (pair (lit read) (%vi-read c screen reader))
                (pair (lit ready?) (fn (_ ms) (%ready? reader ms)))
                (pair (lit write) (fn (_ text) (Term emit 1 text)))
                (pair (lit name) "message")))))
    (Term emit 1 (Str8 append (%esc "[0m") (%esc "[?25l")))
    (Screen repaint screen)))

(def %enter-screen! (fn (_) (Term emit 1 (Str8 append (%esc "[?1049h") (%esc "[?25l")))))
(def %leave-screen! (fn (_) (Term emit 1 (Str8 append (%esc "[0m") (%esc "[?25h") (%esc "[?1049l")))))

; The current form's message sent with the settings at CONFIG.  Where a
; password is asked for, the terminal is given back as it was, TOKEN, for as
; long as that takes.  A failure leaves the form as it is.
(def %send!
  (fn (_ c screen config token)
    (client-say! c "sending...")
    (%show! c screen)
    (def r
      (guard (e (pair (lit failed) e))
        (let ((cfg (send-config config)) (text (client-text c)))
          (pair (lit sent)
            (if (not (send-asks? cfg)) (send-go! cfg text)
              (do (%leave-screen!)
                  (Term restore! 0 token)
                  (def sent (guard (e (pair (lit failed) e)) (pair (lit sent) (send-go! cfg text))))
                  (Term raw! 0)
                  (%enter-screen!)
                  (if (eq? (first sent) (lit failed)) (error (rest sent)) (rest sent))))))))
    (if (eq? (first r) (lit failed))
      (client-say! c (Str8 append "not sent: " (%err-text (rest r))))
      (client-sent! c (first (rest r)) (rest (rest r))))
    (Screen repaint screen)))

(def %task!
  (fn (_ c screen reader config token)
    (def task (client-task! c))
    (match
      ((null? task) ())
      ((eq? task (lit edit)) (%edit! c screen reader))
      (#t (%send! c screen config token)))))

(def %loop
  (fn (self c screen reader config token)
    (%show! c screen)
    (unless (client-quit? c)
      (let ((key (%key c screen reader)))
        (unless (null? key)
          (do (client-key! c key)
              (%task! c screen reader config token)
              (Heap collect)
              (self c screen reader config token)))))))

; The client on ROOT, sending with the settings at CONFIG.  Messages not yet
; kept go to Drafts when the input ends or the client fails.
(def %run
  (fn (_ root config)
    ; x.sh parks the user's terminal on fd 3 while the boot stream holds
    ; fd 0; it is taken back, as x-browse takes it.
    (guard (_ ()) (when (Sys isatty 3) (do (Sys dup2 3 0) (Sys close 3))))
    (if (not (if (Term tty? 0) (Sys isatty 1) #f))
      (do (%say 2 "mail-client: not a terminal\n") 1)
      (do
        (def size (Term window 0))
        (def c (client-make (rest size) (first size) root))
        ; Settings that cannot be read are said so when something is sent.
        (guard (_ ())
          (let ((from (Assoc find (lit from) (send-config config))))
            (unless (null? from) (client-mine! c (rest from)))))
        (def screen (Screen make (rest size) (first size)))
        (def token (Term raw! 0))
        (%enter-screen!)
        (def failed (guard (e e) (do (%loop c screen (%reader) config token) ())))
        (%leave-screen!)
        (Term restore! 0 token)
        (def lost (if (client-quit? c) () (guard (e e) (do (client-keep! c) ()))))
        (List for-each
          (fn (_ e) (%say 2 (Str8 append "mail-client: " (%err-text e) "\n")))
          (List filter (fn (_ e) (not (null? e))) (list failed lost)))
        (if (if (null? failed) (null? lost) #f) 0 1)))))

; --- sending ---

; Standard input, all of it.  x.sh parks the caller's standard input on fd
; 3 while the boot stream holds fd 0; it is taken back where it is there.
(def %read-input
  (fn (_)
    (guard (_ ()) (when (int< -1 (Sys dup2 3 0)) (Sys close 3)))
    (def buf (str-make 65536))
    (let go ((acc ()))
      (let ((n (File read 0 buf 65536)))
        (if (int< n 1)
          (Str8 join "" (List reverse acc))
          (do (Heap collect) (go (pair (Str8 sub 0 n buf) acc))))))))

(def %refused-line
  (fn (_ r) (Str8 append "mail-client: refused " (first r) ": " (Str8 str (first (rest r))) " " (Str8 join " " (rest (rest r))) "\n")))

; Send the message in FILE, else on standard input, with the settings at
; CONFIG, the copy kept under ROOT: the exit status.
(def client-send
  (fn (_ root config file)
    (def r
      (guard (e (pair (lit failed) e))
        (do
          (unless (client-maildir? root) (Err raise (lit io) (Str8 append "not a Maildir: " root) ()))
          (def cfg (send-config config))
          (def text (if (null? file) (%read-input) (File read-all file)))
          (pair (lit sent) (send! root cfg text)))))
    (match
      ((eq? (first r) (lit failed)) (do (%say 2 (Str8 append "mail-client: " (%err-text (rest r)) "\n")) 1))
      ((null? (rest r)) 0)
      (#t (do (List for-each (fn (_ x) (%say 2 (%refused-line x))) (rest r)) 1)))))

; ARGS, the command line after the launcher's options: the exit status.
(def client-main
  (fn (_ args)
    (def opts (Opts parse client-options args))
    (def send? (Opts on? opts "--send"))
    (def root (client-root (if send? () (Opts operands opts))))
    (def config (if (Opts on? opts "--config") (Opts value opts "--config") (send-config-path)))
    (match
      ((not (null? (Opts unknown opts)))
        (do (%say 2 (Str8 append "mail-client: no such option: " (Opts unknown opts) "\n" (Opts usage client-options))) 2))
      ((Opts on? opts "-h") (do (%say 1 (Opts usage client-options)) 0))
      ((Opts on? opts "-V") (do (%say 1 (Str8 append "mail-client " client-version "\n")) 0))
      ((if send? (not (null? (rest (Opts operands opts)))) #f)
        (do (%say 2 (Str8 append "mail-client: --send takes one FILE\n" (Opts usage client-options))) 2))
      (send? (client-send root config
                          (if (null? (Opts operands opts)) () (first (Opts operands opts)))))
      ((not (client-maildir? root)) (do (%say 2 (Str8 append "mail-client: not a Maildir: " root "\n")) 1))
      (#t (%run root config)))))

(provide mail-client/cli client-main client-send client-options client-version client-root client-maildir?)
