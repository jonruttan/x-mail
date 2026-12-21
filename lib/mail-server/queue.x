; # x-mail -- a mail client and a mail server on x-lang
;
; ## lib/mail-server/queue.x -- mail waiting to go to another server
;
; @author [Jon Ruttan](jonruttan@gmail.com)
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)
;
; ROOT/.queue is a Maildir, its name led by a dot so that no user can have
; it.  An entry is one message for the recipients at one domain: lines
; "KEY VALUE" -- from, user, domain, to (one a recipient), first, next and
; tries, and last, the latest failure -- then an empty line, then the
; message with LF line ends.  Maildir deliver writes an entry whole into
; tmp/ and renames it into new/.  A sender claims an entry by renaming it
; into cur/, and puts it back by writing it again into new/ and removing the
; claimed copy, so two senders never take the same one.
(module mail-server/queue)

(import x/core/doors int+ int- int< int= str-byte-len str-byte-sub str-make)
(import x/type/assoc)
(import x/sys/file)
(import x/sys/socket)
(import mail/maildir)

(def queue-dir (fn (_ root) (Str8 append root "/.queue")))

; The sender's socket, where a datagram says an entry was added.  A
; Unix-domain address holds at most 99 bytes (Socket %sockaddr-un).
(def queue-wake-path (fn (_ root) (Str8 append (queue-dir root) "/wake")))

; Tell the sender an entry was added; nothing where no sender listens.
(def queue-wake!
  (fn (_ root)
    (guard (_ ())
      (let ((fd (Socket unix-dgram-connect (queue-wake-path root))))
        (guard (_ ()) (Socket send fd "+"))
        (Socket close fd)))))

; Make the queue if it is not there; answers its directory.
(def queue-ready!
  (fn (_ root)
    (Maildir create! (queue-dir root) (list "INBOX"))
    (queue-dir root)))

; --- entries

; Each envelope line's key, as written and as the alist has it; the last
; three hold numbers.
(def %keys
  (list (pair "from" (lit from)) (pair "user" (lit user)) (pair "domain" (lit domain))
        (pair "last" (lit last)) (pair "first" (lit first)) (pair "next" (lit next)) (pair "tries" (lit tries))))

(def %numeric? (fn (_ key) (List any? (fn (_ k) (eq? k key)) (list (lit first) (lit next) (lit tries)))))

(def %line (fn (_ key value) (Str8 str key " " value "\n")))

; An entry's text: ENV's lines, an alist of the keys above and (to .
; ADDRESSES), then an empty line, then MESSAGE.
(def queue-text
  (fn (_ env message)
    (Str8 append
      (Str8 join ""
        (List map (fn (_ k) (let ((v (Assoc find (rest k) env))) (if (if (null? v) #t (null? (rest v))) "" (%line (first k) (rest v))))) %keys))
      (Str8 join "" (List map (fn (_ a) (%line "to" a)) (Assoc get (lit to) env)))
      "\n"
      message)))

; One envelope line into ENV; a key not above is passed over.
(def %read-line
  (fn (_ env line)
    (def sp (Str8 index-of " " line))
    (if (null? sp) env
      (let ((word (str-byte-sub line 0 sp))
            (value (str-byte-sub line (int+ sp 1) (int- (str-byte-len line) (int+ sp 1)))))
        (def k (List find (fn (_ p) (str=? (first p) word)) %keys))
        (match
          ((str=? word "to") (Assoc put (lit to) (List append (Assoc get (lit to) env) (list value)) env))
          ((null? k) env)
          ((%numeric? (rest k)) (Assoc put (rest k) (%str->number value) env))
          (#t (Assoc put (rest k) value env)))))))

(def %block 8192)

(def %tail (fn (_ s n) (if (int< n (str-byte-len s)) (str-byte-sub s n (int- (str-byte-len s) n)) "")))

; The envelope of the entry at PATH, read a block at a time to its empty
; line; nil where the file is not there or has no empty line within 64 KB.
(def queue-envelope
  (fn (_ path)
    (def fd (File open path (lit rdonly)))
    (if (int< fd 0) ()
      (do
        (def buf (str-make %block))
        (def env
          (let go ((acc "") (env (list (pair (lit to) ()))))
            (def nl (Str8 index-of "\n" acc))
            (match
              ((not (null? nl))
                (if (int= nl 0) env
                  (go (%tail acc (int+ nl 1)) (%read-line env (str-byte-sub acc 0 nl)))))
              ((int< 65536 (str-byte-len acc)) ())
              (#t (let ((k (File read fd buf %block)))
                    (if (int< 0 k)
                      (do (Heap collect) (go (Str8 append acc (str-byte-sub buf 0 k)) env))
                      ()))))))
        (File close fd)
        env))))

; The message of the entry at PATH: what follows the envelope's empty line.
; Smtp send takes it as one string, so it is read whole; the server took it
; within its message size limit.
(def queue-message
  (fn (_ path)
    (def text (File read-all path))
    (def at (Str8 index-of "\n\n" text))
    (if (null? at) "" (%tail text (int+ at 2)))))

; Put a new entry in the queue; answers its name.
(def queue-add!
  (fn (_ root env message)
    (first (Maildir deliver (queue-ready! root) (list "INBOX") (queue-text env message)))))

; The names of the entries waiting, in new/.
(def queue-waiting
  (fn (_ root)
    (def dir (Str8 append (queue-dir root) "/new"))
    (if (eq? (guard (_ ()) (File type dir)) (lit dir))
      (List filter (fn (_ n) (not (Str8 starts? "." n))) (File list-dir dir))
      ())))

(def %new (fn (_ root name) (Str8 append (queue-dir root) "/new/" name)))

(def %cur (fn (_ root name) (Str8 append (queue-dir root) "/cur/" name)))

; Claim the entry NAME: its path in cur/, or nil where another sender took
; it first.
(def queue-claim!
  (fn (_ root name)
    (if (guard (_ #f) (do (File rename (%new root name) (%cur root name)) #t)) (%cur root name) ())))

; Done with the claimed entry at PATH: removed.
(def queue-done! (fn (_ path) (guard (_ ()) (File unlink path))))

; Put the claimed entry at PATH back with ENV, its message kept.
(def queue-again!
  (fn (_ root path env)
    (def message (queue-message path))
    (queue-add! root env message)
    (queue-done! path)))

; Entries a sender claimed and never put back, say after a crash, back into
; new/.  Answers how many.
(def queue-recover!
  (fn (_ root)
    (def dir (Str8 append (queue-dir root) "/cur"))
    (if (not (eq? (guard (_ ()) (File type dir)) (lit dir))) 0
      (let go ((l (File list-dir dir)) (n 0))
        (match
          ((null? l) n)
          ((Str8 starts? "." (first l)) (go (rest l) n))
          (#t (do (guard (_ ()) (File rename (%cur root (first l)) (%new root (first l))))
                  (go (rest l) (int+ n 1)))))))))

(provide mail-server/queue queue-dir queue-wake-path queue-wake! queue-ready! queue-text queue-envelope queue-message queue-add!
         queue-waiting queue-claim! queue-done! queue-again! queue-recover!)
