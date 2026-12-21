; # x-mail -- a mail client and a mail server on x-lang
;
; ## tests/fake-dns.x -- a name server for the relay spec
;
; @author [Jon Ruttan](jonruttan@gmail.com)
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)
;
; Run as its own process, `x -q -f tests/fake-dns.x`, so it is no copy of the
; spec's heap.  FAKE_DNS_PORT is the UDP port it takes on all addresses;
; FAKE_DNS_TABLE a file of lines "QUESTION TYPE:RDATA ...", the question's
; bytes as hex (the name, the type and class IN) and each answer's type
; and RDATA, the RDATA as hex.  A question the table lacks gets an answer
; with no records.  Once bound it writes TABLE.ready; it serves until it is
; stopped.
(import x/sys/socket)
(import x/sys/posix)
(import x/sys/file)
(import x/codec/bytes)

(def %table
  (List map
    (fn (_ line)
      (def words (List filter (fn (_ w) (< 0 (Str8 length w))) (Str8 split " " line)))
      (pair (first words)
            (List map (fn (_ a) (let ((p (Str8 split ":" a))) (pair (%str->number (first p)) (first (rest p))))) (rest words))))
    (List filter (fn (_ l) (< 0 (Str8 length l))) (Str8 split "\n" (File read-all (Sys getenv "FAKE_DNS_TABLE"))))))

(def %answer
  (fn (_ q n)
    (def question (Bytes sub q 12 (- n 12)))
    (def hit (List find (fn (_ t) (str=? (first t) (Bytes hex question))) %table))
    (def answers (if (null? hit) () (rest hit)))
    (def w (Bytes writer))
    (Bytes put w (Bytes sub q 0 2))
    ; QR, RD and RA set; noerror
    (Bytes put-u16 w 33152)
    (Bytes put-u16 w 1)
    (Bytes put-u16 w (List length answers))
    (Bytes put-u16 w 0)
    (Bytes put-u16 w 0)
    (Bytes put w question)
    (List for-each
      (fn (_ a)
        (def rd (Bytes of-hex (rest a)))
        ; the name: a pointer to the question's, at offset 12
        (Bytes put w (Bytes of-hex "c00c"))
        (Bytes put-u16 w (first a))
        (Bytes put-u16 w 1)
        (Bytes put-u32 w 300)
        (Bytes put-u16 w (Bytes length rd))
        (Bytes put w rd))
      answers)
    (Bytes copy (Bytes written w))))

(def %fd (Socket udp-bind (%str->number (Sys getenv "FAKE_DNS_PORT"))))
(File write-all (Str8 append (Sys getenv "FAKE_DNS_TABLE") ".ready") "")

(let go ()
  (def got (Socket recv-from-run %fd 512))
  (def out (%answer (list (first (first got)) 0 (rest (first got))) (rest (first got))))
  (Socket send-to-run %fd (pair (first out) (Bytes length out)) (first (rest got)) (rest (rest got)))
  ; x collects only when asked: each datagram's garbage goes here
  (Heap collect)
  (go))
