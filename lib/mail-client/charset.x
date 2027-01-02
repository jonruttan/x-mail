; # x-mail -- a mail client on x-lang
;
; ## lib/mail-client/charset.x -- text from a message, as UTF-8
;
; @author [Jon Ruttan](jonruttan@gmail.com)
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)
;
; What is sent says it is UTF-8, so text quoted from a message has to be.
(module mail-client/charset)

(import x/core/doors char->int int+ int- int< int= str-byte-len str-byte-ref str-byte-sub)
(import x/codec/utf8 utf8-encode)

; Windows-1252's characters 128 to 159, as the WHATWG Encoding Standard's
; index has them.  From 160 on its characters are their own code points.
(def %cp1252
  (list 8364 129 8218 402 8222 8230 8224 8225 710 8240 352 8249 338 141 381 143
        144 8216 8217 8220 8221 8226 8211 8212 732 8482 353 8250 339 157 382 376))

(def %byte (fn (_ s i) (char->int (str-byte-ref s i))))

; The bytes that follow lead byte B in UTF-8, or nil where it leads nothing.
(def %following
  (fn (_ b)
    (match ((int< b 128) 0) ((int< b 194) ()) ((int< b 224) 1) ((int< b 240) 2) ((int< b 245) 3) (#t ()))))

(def %utf8?
  (fn (_ s)
    (def n (str-byte-len s))
    (let go ((i 0) (more 0))
      (match
        ((int= i n) (int= more 0))
        ((int= more 0)
          (let ((f (%following (%byte s i)))) (if (null? f) #f (go (int+ i 1) f))))
        ((if (int< 127 (%byte s i)) (int< (%byte s i) 192) #f) (go (int+ i 1) (int- more 1)))
        (#t #f)))))

(def %from-1252
  (fn (_ s)
    (def n (str-byte-len s))
    (let go ((i 0) (from 0) (out ()))
      (match
        ((int= i n) (Str8 join "" (List reverse (pair (str-byte-sub s from (int- n from)) out))))
        ((int< (%byte s i) 128) (go (int+ i 1) from out))
        (#t
          (let ((b (%byte s i)))
            (go (int+ i 1) (int+ i 1)
              (pair (bytes->str (utf8-encode (if (int< b 160) (List ref (int- b 128) %cp1252) b)))
                    (pair (str-byte-sub s from (int- i from)) out)))))))))

; TEXT where it is UTF-8, else TEXT read as Windows-1252, which holds
; ISO-8859-1's characters too.
(def charset-utf8 (fn (_ text) (if (%utf8? text) text (%from-1252 text))))

(provide mail-client/charset charset-utf8)
