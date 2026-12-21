; # x-mail -- a mail client and a mail server on x-lang
;
; ## lib/mail-server/date.x -- the date a trace field or a notice carries
;
; @author [Jon Ruttan](jonruttan@gmail.com)
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)
(module mail-server/date)

(import x/core/doors int- int< int=)
(import x/type/assoc)
(import x/sys/date)


(def %two (fn (_ n) (if (int< n 10) (Str8 str "0" n) (Str8 str n))))

(def %nth (fn (_ l i) (if (int= i 0) (first l) (%nth (rest l) (int- i 1)))))

; Unix seconds as an RFC 5322 3.3 date-time in UTC: "Wed, 02 Dec 2026
; 10:00:00 +0000".
(def server-date
  (fn (_ secs)
    (def d (Date from-unix secs))
    (def at (fn (_ k) (Assoc get k d)))
    (Str8 str (%nth (list "Sun" "Mon" "Tue" "Wed" "Thu" "Fri" "Sat") (at (lit wday))) ", "
              (%two (at (lit day))) " "
              (%nth (list "Jan" "Feb" "Mar" "Apr" "May" "Jun" "Jul" "Aug" "Sep" "Oct" "Nov" "Dec") (int- (at (lit month)) 1)) " "
              (at (lit year)) " "
              (%two (at (lit hour))) ":" (%two (at (lit minute))) ":" (%two (at (lit second))) " +0000")))

(provide mail-server/date server-date)
