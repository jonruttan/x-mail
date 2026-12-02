; # x-mail -- a mail client and a mail server on x-lang
;
; ## lib/mail-server/users.x -- who may log in, and where each user's mail is
;
; @author [Jon Ruttan](jonruttan@gmail.com)
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)
;
; Under the server's ROOT, ROOT/USER is USER's Maildir and ROOT/passwd holds
; a line USER:HASH a user who may log in.  HASH is a crypt(3) hash Crypt
; makes: $6$ (SHA-512), $5$ (SHA-256), $1$ (MD5) or the traditional
; thirteen-character DES one; a line may carry more fields after another
; colon, which are not read.  The server never writes the file and keeps no
; password: a login hashes what the client sent with the line's own salt and
; compares.
;
; The file is read a block at a time, each line looked at as it comes, and
; the read stops at the user's line; a line longer than a block is not read.
(module mail-server/users)

(import x/core/doors char->int int+ int- int< int= str-byte-len str-byte-ref str-byte-sub str-make)
(import x/sys/file)
(import x/codec/crypt)

; A user name the server takes: printable ASCII (0x21-0x7E) with no / or :,
; not led by a dot -- one directory under ROOT, and one passwd field.
(def %byte-of (fn (_ s) (char->int (str-byte-ref s 0))))

; Whether byte B may stand in a user name.
(def %name-byte?
  (fn (_ b)
    (match
      ((int< b 33) #f)
      ((int< 126 b) #f)
      ((int= b (%byte-of "/")) #f)
      ((int= b (%byte-of ":")) #f)
      (#t #t))))

(def users-name?
  (fn (_ name)
    (match
      ((not (str? name)) #f)
      ((int= (str-byte-len name) 0) #f)
      ((int= (%byte-of name) (%byte-of ".")) #f)
      (#t (let go ((i 0))
            (match
              ((int= i (str-byte-len name)) #t)
              ((%name-byte? (char->int (str-byte-ref name i))) (go (int+ i 1)))
              (#t #f)))))))

(def %dir? (fn (_ path) (eq? (guard (_ ()) (File type path)) (lit dir))))

; Whether PATH is a Maildir: a directory with cur, new and tmp in it.
(def %maildir?
  (fn (_ path) (List all? (fn (_ d) (%dir? (Str8 append path "/" d))) (list "" "cur" "new" "tmp"))))

; USER's Maildir under ROOT, or nil when the name is not one the server takes
; or no Maildir is there.  The name must be a directory's name as ROOT lists
; it: on a file system that ignores case, ROOT/Ann would open ann's.
(def users-store
  (fn (_ root user)
    (if (not (users-name? user)) ()
      (let ((dir (Str8 append root "/" user)))
        (if (if (%maildir? dir) (List any? (fn (_ n) (str=? n user)) (File list-dir root)) #f) dir ())))))

(def %block 8192)

(def %tail (fn (_ s n) (if (int< n (str-byte-len s)) (str-byte-sub s n (int- (str-byte-len s) n)) "")))

; A passwd line's hash: what follows PREFIX, to the next colon, a CR at the
; end taken off.
(def %hash-of
  (fn (_ line prefix)
    (def rest-of (%tail line (str-byte-len prefix)))
    (def colon (Str8 index-of ":" rest-of))
    (def field (if (null? colon) rest-of (str-byte-sub rest-of 0 colon)))
    (if (Str8 ends? "\r" field) (str-byte-sub field 0 (int- (str-byte-len field) 1)) field)))

; The hash ROOT/passwd gives USER, or nil where the file or the line is not
; there.
(def users-hash
  (fn (_ root user)
    (def fd (File open (Str8 append root "/passwd") (lit rdonly)))
    (if (int< fd 0) ()
      (do
        (def buf (str-make %block))
        (def prefix (Str8 append user ":"))
        (def found
          (let go ((acc ""))
            (def nl (Str8 index-of "\n" acc))
            (match
              ((not (null? nl))
                (let ((line (str-byte-sub acc 0 nl)))
                  (if (Str8 starts? prefix line) (%hash-of line prefix) (go (%tail acc (int+ nl 1))))))
              ((int< %block (str-byte-len acc)) ())
              (#t (let ((k (File read fd buf %block)))
                    (if (int< 0 k)
                      (do (Heap collect) (go (Str8 append acc (str-byte-sub buf 0 k))))
                      (if (Str8 starts? prefix acc) (%hash-of acc prefix) ())))))))
        (File close fd)
        found))))

; Whether PASSWORD hashed with HASH's salt makes HASH; a hash in a form Crypt
; does not make matches nothing.
(def users-crypt-match?
  (fn (_ password hash)
    (def made
      (guard (_ ())
        (match
          ((Str8 starts? "$6$" hash) (Crypt sha512 password (%tail hash 3)))
          ((Str8 starts? "$5$" hash) (Crypt sha256 password (%tail hash 3)))
          ((Str8 starts? "$1$" hash) (Crypt md5 password (%tail hash 3)))
          ((Str8 starts? "$" hash) ())
          ((int= (str-byte-len hash) 13) (Crypt des password hash))
          (#t ()))))
    (if (null? made) #f (str=? made hash))))

; Whether USER may log in with PASSWORD: a name the server takes, a Maildir
; under ROOT, and a passwd line whose hash PASSWORD makes.
(def users-check
  (fn (_ root user password)
    (if (null? (users-store root user)) #f
      (let ((hash (users-hash root user)))
        (if (null? hash) #f (users-crypt-match? password hash))))))

; The user ADDRESS is for: its local part, before its last @ (all of it with
; none, as RCPT TO:<postmaster> is), where that names a user with a Maildir
; under ROOT; nil otherwise.
(def users-local
  (fn (_ root address)
    (def at
      (let go ((i (int- (str-byte-len address) 1)))
        (match
          ((int< i 0) ())
          ((int= (char->int (str-byte-ref address i)) (%byte-of "@")) i)
          (#t (go (int- i 1))))))
    (def user (if (null? at) address (str-byte-sub address 0 at)))
    (if (null? (users-store root user)) () user)))

(provide mail-server/users users-name? users-store users-hash users-crypt-match? users-check users-local)
