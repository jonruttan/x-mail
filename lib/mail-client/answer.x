; # x-mail -- a mail client on x-lang
;
; ## lib/mail-client/answer.x -- the message a reply or a forward starts as
;
; @author [Jon Ruttan](jonruttan@gmail.com)
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)
;
; Each takes a message's text and answers the text of a new one, for a form
; to hold.  A reply goes to the message's Reply-To, else its From; to all, its
; other To and Cc addresses go in Cc, the reader's own left out.  A reply to
; the reader's own message goes where that one went.  Its In-Reply-To and
; References (RFC 5322 3.6.4) put it in the same thread, and the text is
; quoted.  A forward has the text under the message's own fields, and is the
; start of a thread.
(module mail-client/answer)

(import mail-client/charset charset-utf8)
(import mail/message)
(import mail/mime)
(import mail-client/store store-text store-files)
(import mail-client/compose compose-addresses)

; --- Fields ---

(def %words (fn (_ m name) (let ((v (Message field m name))) (if (null? v) "" (charset-utf8 (Message decode-words v))))))

; The addresses in every NAME field of M, (NAME . ADDRESS) pairs.
(def %people
  (fn (_ m name)
    (List map (fn (_ a) (pair (charset-utf8 (Message decode-words (first a))) (rest a)))
      (List flat-map (fn (_ v) (Message addresses v)) (Message values m name)))))

(def %in? (fn (_ address l) (List any? (fn (_ a) (Str8 ci=? a address)) l)))

; The people of L whose address is not in BUT, each address once.
(def %others
  (fn (_ l but)
    (let go ((l l) (seen but) (acc ()))
      (match
        ((null? l) (List reverse acc))
        ((%in? (rest (first l)) seen) (go (rest l) seen acc))
        (#t (go (rest l) (pair (rest (first l)) seen) (pair (first l) acc)))))))

; SUBJECT with PREFIX before it, unless it begins with one of MARKS.
(def %subject
  (fn (_ prefix marks subject)
    (def s (Str8 trim subject))
    (match
      ((List any? (fn (_ p) (Str8 starts? p (Str8 downcase s))) marks) s)
      (#t (Str8 trim-right (Str8 append prefix s))))))

; The fields that put a reply to M in its thread; none where M has no
; Message-ID.
(def %thread
  (fn (_ m)
    (def id (Message field m "Message-ID"))
    (def before
      (let ((refs (Message field m "References")))
        (if (null? refs) (Message field m "In-Reply-To") refs)))
    (if (null? id) ()
      (list (pair "In-Reply-To" id)
            (pair "References" (if (null? before) id (Str8 append (Str8 trim before) " " id)))))))

; A new message of FIELDS, less the empty ones, and the text BODY.
(def %message
  (fn (_ fields body)
    (def part (Mime text body))
    (Message write
      (Message make
        (List append (List filter (fn (_ f) (not (str=? (rest f) ""))) fields)
                     (list (pair "MIME-Version" "1.0"))
                     (Message fields part))
        (Message body part)))))

(def %field-of (fn (_ name people) (pair name (compose-addresses people))))

; The message TEXT's own text, no blank lines at its end.
(def %text (fn (_ text) (Str8 trim-right (store-text text))))

; --- Replying ---

(def %quote
  (fn (_ text)
    (if (str=? text "") ""
      (Str8 append
        (Str8 join "\n" (List map (fn (_ l) (if (str=? l "") ">" (Str8 append "> " l))) (Str8 split "\n" text)))
        "\n"))))

; "On DATE, NAME wrote:", without the date where M has none.
(def %wrote
  (fn (_ m)
    (def from (%people m "From"))
    (def who (match ((null? from) "somebody") ((str=? (first (first from)) "") (rest (first from))) (#t (first (first from)))))
    (def date (%words m "Date"))
    (if (str=? date "") (Str8 append who " wrote:\n") (Str8 append "On " date ", " who " wrote:\n"))))

; The reply to the message TEXT, to everybody it went to when ALL?.  MINE is
; the reader's own addresses.
(def answer-reply
  (fn (_ text mine all?)
    (def m (Message parse text))
    (def from (%people m "From"))
    (def own? (List any? (fn (_ a) (%in? (rest a) mine)) from))
    (def to (%others
              (match
                (own? (%people m "To"))
                ((not (null? (%people m "Reply-To"))) (%people m "Reply-To"))
                (#t from))
              ()))
    (def cc
      (if all? (%others (List append (if own? () (%people m "To")) (%people m "Cc")) (List append mine (List map rest to))) ()))
    (%message
      (List append
        (list (%field-of "To" to) (%field-of "Cc" cc)
              (pair "Subject" (Message encode-words (%subject "Re: " (list "re:") (%words m "Subject")))))
        (%thread m))
      (Str8 append (%wrote m) (%quote (%text text)) "\n"))))

; --- Forwarding ---

(def %fwd-line "---------- Forwarded message ----------\n")

; The message TEXT forwarded, to nobody yet: its files are named, not
; carried.
(def answer-forward
  (fn (_ text)
    (def m (Message parse text))
    (def files (store-files text))
    (def heads
      (List append
        (List filter (fn (_ f) (not (str=? (rest f) "")))
          (List map (fn (_ n) (pair n (%words m n))) (list "From" "Date" "Subject" "To" "Cc")))
        (if (null? files) () (list (pair "Not attached" (charset-utf8 (Str8 join ", " files)))))))
    (%message
      (list (pair "Subject" (Message encode-words (%subject "Fwd: " (list "fwd:" "fw:") (%words m "Subject")))))
      (Str8 append "\n" %fwd-line
        (Str8 join "" (List map (fn (_ f) (Str8 append (first f) ": " (rest f) "\n")) heads))
        "\n" (%text text) "\n"))))

(provide mail-client/answer answer-reply answer-forward)
