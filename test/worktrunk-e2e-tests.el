;;; worktrunk-e2e-tests.el --- End-to-end tests against a real wt binary  -*- lexical-binding: t; -*-

;; Copyright (C) 2024-2026  Naoya Yamashita

;; Author: Naoya Yamashita <conao3@gmail.com>
;; URL: https://github.com/conao3/worktrunk.el

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <http://www.gnu.org/licenses/>.

;;; Commentary:

;; End-to-end tests for `worktrunk' that run the real wt executable found
;; on PATH against temporary Git repositories.  Loading this file fails
;; when wt is missing, so the suite never passes without exercising it.


;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'cort)
(require 'worktrunk)

(unless (executable-find worktrunk-executable)
  (error "End-to-end tests require wt on PATH"))

(defun worktrunk-e2e--git (&rest args)
  "Run git with ARGS in `default-directory'."
  (with-temp-buffer
    (unless (eq 0 (apply #'call-process "git" nil t nil args))
      (error "Command git %S failed: %s" args (buffer-string)))))

(defun worktrunk-e2e--call-with-repo (function)
  "Call FUNCTION inside a clone whose origin has main, topic and shared.
A second remote named upstream also has shared.  The user configuration
of wt turns on every [list] option that would change a query and skips the
offer to set up an installed coding agent for commit messages."
  (let* ((root (file-truename (make-temp-file "worktrunk-e2e-" t)))
         (home (expand-file-name "home" root))
         (config (expand-file-name ".config/worktrunk/config.toml" home))
         (source (file-name-as-directory (expand-file-name "source" root)))
         (repo (file-name-as-directory (expand-file-name "repo" root)))
         (process-environment
          (append (list (concat "HOME=" home)
                        (concat "XDG_CONFIG_HOME=" (expand-file-name ".config" home))
                        "GIT_CONFIG_GLOBAL=/dev/null"
                        "GIT_CONFIG_NOSYSTEM=1"
                        "GIT_AUTHOR_NAME=Fixture"
                        "GIT_AUTHOR_EMAIL=fixture@example.invalid"
                        "GIT_COMMITTER_NAME=Fixture"
                        "GIT_COMMITTER_EMAIL=fixture@example.invalid")
                  process-environment))
         (before (buffer-list)))
    (unwind-protect
        (progn
          (make-directory (file-name-directory config) t)
          (with-temp-file config
            (insert "skip-commit-generation-prompt = true\n"
                    "[list]\njson-schema = 1\nfull = true\n"
                    "branches = true\nremotes = true\n"))
          (make-directory source)
          (let ((default-directory source))
            (worktrunk-e2e--git "init" "--quiet" "-b" "main")
            (with-temp-file (expand-file-name "note.txt" source) (insert "one\n"))
            (worktrunk-e2e--git "add" ".")
            (worktrunk-e2e--git "commit" "--quiet" "-m" "Initial commit")
            (worktrunk-e2e--git "branch" "topic")
            (worktrunk-e2e--git "branch" "shared"))
          (let ((default-directory (file-name-as-directory root)))
            (worktrunk-e2e--git "clone" "--quiet" source repo))
          (let ((default-directory repo))
            (worktrunk-e2e--git "remote" "add" "upstream" source)
            (worktrunk-e2e--git "fetch" "--quiet" "upstream")
            ;; Accept closing buffers left in removed worktrees.
            (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_prompt) t)))
              (save-window-excursion
                (funcall function)))))
      (dolist (buffer (cl-set-difference (buffer-list) before))
        (unless (string-prefix-p " " (buffer-name buffer))
          (let ((kill-buffer-query-functions nil))
            (kill-buffer buffer))))
      (delete-directory root t))))

(defmacro worktrunk-e2e--with-repo (&rest body)
  "Run BODY through `worktrunk-e2e--call-with-repo'."
  (declare (indent 0))
  `(worktrunk-e2e--call-with-repo (lambda () ,@body)))

(defun worktrunk-e2e--finish (terminal)
  "Wait for the command in TERMINAL and return its exit status."
  (let ((process (buffer-local-value 'worktrunk--last-process terminal))
        (deadline (+ (float-time) 30)))
    (while (and (process-live-p process) (< (float-time) deadline))
      (accept-process-output process 0.05))
    (when (process-live-p process)
      (error "Command wt did not finish: %s"
             (with-current-buffer terminal (buffer-string))))
    (accept-process-output process 0.05)
    (process-exit-status process)))

(defun worktrunk-e2e--git-output (&rest args)
  "Return the trimmed output of git with ARGS."
  (with-temp-buffer
    (apply #'call-process "git" nil t nil args)
    (string-trim (buffer-string))))

(defun worktrunk-e2e--worktree (name)
  "Return the default wt path of the worktree for branch NAME."
  (concat (directory-file-name default-directory) "." name))

(defun worktrunk-e2e--rows ()
  "Return an alist from branch to displayed status and divergence."
  (mapcar (lambda (item)
            (let ((row (cadr (worktrunk-list--entry item))))
              (list (substring-no-properties (aref row 0))
                    (substring-no-properties (aref row 2))
                    (aref row 3))))
          (worktrunk--worktrees)))

(cort-deftest worktrunk-e2e/user-config-isolation
  '((:equal
     (worktrunk-e2e--with-repo
       (list (worktrunk-e2e--rows)
             (sort (mapcar #'car (worktrunk--branch-candidates t t)) #'string<)))
     '((("main" "Clean" ""))
       ("main" "origin/shared" "origin/topic"
        "upstream/main" "upstream/shared" "upstream/topic")))))

(cort-deftest worktrunk-e2e/switch-remote-branch
  '((:equal
     ;; A remote-qualified name creates the local branch tracking that remote.
     (worktrunk-e2e--with-repo
       (worktrunk-e2e--git "remote" "remove" "upstream")
       (let* ((path (worktrunk-e2e--worktree "topic"))
              (terminal (worktrunk-switch "origin/topic")))
         (list (worktrunk-e2e--finish terminal)
               (equal (buffer-local-value 'default-directory terminal)
                      (file-name-as-directory path))
               (buffer-local-value 'major-mode (window-buffer (selected-window)))
               (worktrunk-e2e--git-output
                "rev-parse" "--abbrev-ref" "topic@{upstream}"))))
     '(0 t dired-mode "origin/topic"))
    (:equal
     ;; A branch on several remotes needs `checkout.defaultRemote'.
     (worktrunk-e2e--with-repo
       (let ((ambiguous (worktrunk-e2e--finish (worktrunk-switch "upstream/shared"))))
         (worktrunk-e2e--git "config" "checkout.defaultRemote" "upstream")
         (list (zerop ambiguous)
               (worktrunk-e2e--finish (worktrunk-switch "upstream/shared"))
               (worktrunk-e2e--git-output
                "rev-parse" "--abbrev-ref" "shared@{upstream}"))))
     '(nil 0 "upstream/shared"))))

(cort-deftest worktrunk-e2e/path-targets
  '((:equal
     ;; Paths select worktrees with a branch as well as detached ones.
     (worktrunk-e2e--with-repo
       (let ((feature (worktrunk-e2e--worktree "feature"))
             (detached (worktrunk-e2e--worktree "detached")))
         (worktrunk-e2e--git "worktree" "add" "--quiet" "-b" "feature" feature)
         (worktrunk-e2e--git "worktree" "add" "--quiet" "--detach" detached)
         (list (mapcar (lambda (path)
                         (let ((terminal (worktrunk-switch path)))
                           (list (worktrunk-e2e--finish terminal)
                                 (equal (buffer-local-value 'default-directory terminal)
                                        (file-name-as-directory path)))))
                       (list feature detached))
               (mapcar (lambda (path)
                         (list (worktrunk-e2e--finish (worktrunk-remove path))
                               (file-directory-p path)))
                       (list feature detached))
               (worktrunk-e2e--git-output "branch" "--list" "feature"))))
     '(((0 t) (0 t)) ((0 nil) (0 nil)) ""))))

(cort-deftest worktrunk-e2e/list-status
  '((:equal
     (worktrunk-e2e--with-repo
       (let ((repo default-directory))
         (dolist (name '("locked" "dirty" "gone" "conflict"))
           (worktrunk-e2e--git "worktree" "add" "--quiet" "-b" name
                               (worktrunk-e2e--worktree name)))
         (worktrunk-e2e--git "worktree" "lock" (worktrunk-e2e--worktree "locked"))
         (with-temp-file (expand-file-name "new.txt" (worktrunk-e2e--worktree "dirty"))
           (insert "new\n"))
         (delete-directory (worktrunk-e2e--worktree "gone") t)
         (dolist (step `(("main" ,repo "main\n")
                         ("conflict" ,(worktrunk-e2e--worktree "conflict") "conflict\n")))
           (let ((default-directory (file-name-as-directory (nth 1 step))))
             (with-temp-file "note.txt" (insert (nth 2 step)))
             (worktrunk-e2e--git "commit" "--quiet" "-am" (car step))))
         (let ((default-directory
                (file-name-as-directory (worktrunk-e2e--worktree "conflict"))))
           (call-process "git" nil nil nil "merge" "main"))
         (sort (worktrunk-e2e--rows)
               (lambda (a b) (string< (car a) (car b))))))
     '(("conflict" "Conflicted" "+1/-1")
       ("dirty" "Dirty" "+0/-1")
       ("gone" "Prunable" "")
       ("locked" "Locked" "+0/-1")
       ("main" "Clean" "")))
    (:equal
     ;; Uncommitted changes stop a plain removal but not a forced one.
     (worktrunk-e2e--with-repo
       (let ((dirty (worktrunk-e2e--worktree "dirty")))
         (worktrunk-e2e--git "worktree" "add" "--quiet" "-b" "dirty" dirty)
         (with-temp-file (expand-file-name "new.txt" dirty) (insert "new\n"))
         (list (zerop (worktrunk-e2e--finish (worktrunk-remove "dirty")))
               (file-directory-p dirty)
               (worktrunk-e2e--finish (worktrunk-remove "dirty" t))
               (file-directory-p dirty))))
     '(nil t 0 nil))))

(defun worktrunk-e2e--cleanup-row (path)
  "Move to the cleanup entry for PATH and return its columns."
  (goto-char (point-min))
  (while (and (not (eobp)) (not (equal path (car (tabulated-list-get-id)))))
    (forward-line))
  (should (tabulated-list-get-entry)))

(ert-deftest worktrunk-cleanup-unsaved ()
  (worktrunk-e2e--with-repo
   (let* ((path (worktrunk-e2e--worktree "review"))
          (file (expand-file-name "note.txt" path))
          (buf (generate-new-buffer "review-note")))
     (worktrunk-e2e--git "worktree" "add" "-b" "review" path)
     (with-current-buffer buf
       (setq buffer-file-name file))
     (worktrunk-cleanup-preview)
     (should (string-match-p "review-note" (aref (worktrunk-e2e--cleanup-row path) 4)))
     (cl-letf (((symbol-function 'worktrunk-remove)
                (lambda (&rest _) (ert-fail "Unexpected removal")))
               ((symbol-function 'worktrunk--confirm-remove)
                (lambda (&rest _)
                  (with-current-buffer buf (insert "unsaved"))
                  t)))
       (should-error (worktrunk-cleanup-remove) :type 'user-error)
       (let ((row (worktrunk-e2e--cleanup-row path)))
         (should (equal "UNSAVED" (aref row 0)))
         (should (string-match-p "[*] review-note" (aref row 4))))
       (should-error (worktrunk-cleanup-remove) :type 'user-error)
       (should (buffer-modified-p buf))
       (should (file-exists-p file))))))

(ert-deftest worktrunk-cleanup-git-state ()
  (worktrunk-e2e--with-repo
   (let ((path (worktrunk-e2e--worktree "local")))
     (worktrunk-e2e--git "worktree" "add" "-b" "local" path)
     (with-temp-file (expand-file-name "new.txt" path) (insert "new"))
     (worktrunk-cleanup-preview)
     (should (equal "Dirty" (aref (worktrunk-e2e--cleanup-row path) 1)))
     (should-error (worktrunk-cleanup-remove) :type 'user-error)
     (worktrunk-e2e--git "-C" path "add" ".")
     (worktrunk-e2e--git "-C" path "commit" "-m" "Local")
     (worktrunk-cleanup-refresh)
     (let ((row (worktrunk-e2e--cleanup-row path)))
       (should (equal "Unpushed" (aref row 0)))
       (should (equal "1" (aref row 2))))
     (should-error (worktrunk-cleanup-remove) :type 'user-error))))

(ert-deftest worktrunk-cleanup-unknown-count ()
  (worktrunk-e2e--with-repo
   (let ((path (worktrunk-e2e--worktree "unknown")))
     (worktrunk-e2e--git "worktree" "add" "-b" "unknown" path)
     (worktrunk-cleanup-preview)
     (should (equal "Ready" (aref (worktrunk-e2e--cleanup-row path) 0)))
     (cl-letf (((symbol-function 'worktrunk--unpushed-counts) (lambda (_) nil)))
       (should-error (worktrunk-cleanup-remove) :type 'user-error)
       (should (equal "Unknown" (aref (worktrunk-e2e--cleanup-row path) 0)))
       (should (file-directory-p path))))))

(ert-deftest worktrunk-cleanup-confirm ()
  (worktrunk-e2e--with-repo
   (let ((path (worktrunk-e2e--worktree "ready")))
     (worktrunk-e2e--git "worktree" "add" "-b" "ready" path)
     (worktrunk-cleanup-preview)
     (should (equal "Main" (aref (tabulated-list-get-entry) 0)))
     (should-error (worktrunk-cleanup-remove) :type 'user-error)
     (call-interactively (key-binding (kbd "s")))
     (should (equal "Ready" (aref (tabulated-list-get-entry) 0)))
     (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) nil)))
       (should-not (worktrunk-cleanup-remove)))
     (should (file-directory-p path))
     (should (zerop (worktrunk-e2e--finish (worktrunk-cleanup-remove))))
     (should-not (file-directory-p path)))))

(defmacro worktrunk-e2e--with-close-prompts (prompts &rest body)
  "Run BODY, accepting every question and recording its text in PROMPTS."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'yes-or-no-p)
              (lambda (prompt) (push prompt ,prompts) t)))
     ,@body))

(defun worktrunk-e2e--wait-until (predicate)
  "Run timers until PREDICATE returns non-nil, for at most 30 seconds."
  (let ((deadline (+ (float-time) 30)))
    (while (and (not (funcall predicate)) (< (float-time) deadline))
      (accept-process-output nil 0.05))
    (should (funcall predicate))))

(ert-deftest worktrunk-merge-closes-buffers ()
  ;; wt removes the merged worktree in the background after it exits.
  (dolist (start '("" "sub/"))
    (worktrunk-e2e--with-repo
     (let ((path (file-name-as-directory (worktrunk-e2e--worktree "feat")))
           prompts buffers)
       (worktrunk-e2e--git "worktree" "add" "-b" "feat" path)
       (make-directory (expand-file-name "sub" path))
       (with-temp-file (expand-file-name "sub/a.txt" path) (insert "a\n"))
       (worktrunk-e2e--git "-C" path "add" ".")
       (worktrunk-e2e--git "-C" path "commit" "-m" "Add a")
       (setq buffers (mapcar (lambda (name)
                               (find-file-noselect (expand-file-name name path)))
                             '("note.txt" "sub/a.txt")))
       (worktrunk-e2e--with-close-prompts prompts
         (let ((default-directory (expand-file-name start path)))
           (should (zerop (worktrunk-e2e--finish (worktrunk-merge)))))
         (worktrunk-e2e--wait-until (lambda () prompts)))
       (should-not (file-directory-p path))
       (should (equal (list (format "Close 2 buffers visiting removed worktree %s? "
                                    path))
                      prompts))
       (should-not (seq-some #'buffer-live-p buffers))))))

(ert-deftest worktrunk-remove-closes-symlinked-buffers ()
  (worktrunk-e2e--with-repo
   (let* ((path (worktrunk-e2e--worktree "linked"))
          (link (concat path "-link"))
          prompts buffer moved)
     (worktrunk-e2e--git "worktree" "add" "-b" "linked" path)
     (make-symbolic-link path link)
     (setq buffer (find-file-noselect (expand-file-name "note.txt" link))
           moved (generate-new-buffer "moved"))
     (with-current-buffer moved
       (setq buffer-file-name (expand-file-name "moved.txt" link)))
     (worktrunk-e2e--with-close-prompts prompts
       (let ((terminal (worktrunk-remove path)))
         ;; A buffer that left the worktree in the meantime stays open.
         (with-current-buffer moved
           (setq buffer-file-name (expand-file-name "moved.txt" default-directory)))
         (should (zerop (worktrunk-e2e--finish terminal))))
       (worktrunk-e2e--wait-until (lambda () prompts)))
     (should (= 1 (length prompts)))
     (should-not (buffer-live-p buffer))
     (should (buffer-live-p moved)))))

(ert-deftest worktrunk-close-prompt-surviving-directory ()
  (worktrunk-e2e--with-repo
   (find-file-noselect (expand-file-name "note.txt"))
   (let (prompts delays)
     (worktrunk-e2e--with-close-prompts prompts
       (cl-letf (((symbol-function 'run-at-time)
                  (lambda (delay &rest _) (push delay delays))))
         (worktrunk--prompt-close-removed-buffers
          default-directory nil (+ (float-time) 60))
         (should (equal (list worktrunk--removal-poll-interval) delays))
         (worktrunk--prompt-close-removed-buffers default-directory nil 0)))
     (should (= 1 (length delays)))
     (should-not prompts))))

(ert-deftest worktrunk-list-nested-repository ()
  (dolist (nested-first '(nil t))
    (worktrunk-e2e--with-repo
     (let* ((outer default-directory)
            (nested (expand-file-name "nested/" outer))
            (open (lambda (directory)
                    (let ((default-directory directory))
                      (worktrunk-list)
                      (cons (current-buffer)
                            (mapcar #'cdar tabulated-list-entries))))))
       (make-directory (expand-file-name "sub" nested) t)
       (worktrunk-e2e--git "-C" nested "init" "--quiet" "-b" "main")
       (worktrunk-e2e--git "-C" nested "commit" "--quiet" "--allow-empty" "-m" "N")
       (let* ((order (if nested-first (list nested outer) (list outer nested)))
              (first (funcall open (car order)))
              (second (funcall open (cadr order))))
         (should-not (eq (car first) (car second)))
         (should (equal (list (directory-file-name (car order))) (cdr first)))
         (should (equal (list (directory-file-name (cadr order))) (cdr second)))
         (should (eq (car (if nested-first first second))
                     (car (funcall open (expand-file-name "sub/" nested))))))))))

(ert-deftest worktrunk-unpushed-counts-edge-cases ()
  (worktrunk-e2e--with-repo
   (let ((repo (directory-file-name default-directory))
         (unborn (worktrunk-e2e--worktree "unborn"))
         (trees (mapcar (lambda (n) (worktrunk-e2e--worktree (format "ahead %d" n)))
                        (number-sequence 1 6))))
     (worktrunk-e2e--git "init" "--quiet" unborn)
     (seq-do-indexed
      (lambda (path index)
        (worktrunk-e2e--git "worktree" "add" "--detach" path)
        (dotimes (_ (1+ index))
          (worktrunk-e2e--git "-C" path "commit" "--allow-empty" "-m" "Ahead")))
      trees)
     (let* ((before (process-list))
            (buffers (buffer-list))
            (paths (append (list repo unborn "/nonexistent-worktrunk") trees))
            (counts (worktrunk--unpushed-counts paths)))
       (should (equal '(0 nil nil 1 2 3 4 5 6)
                      (mapcar (lambda (path) (cdr (assoc path counts))) paths)))
       (should-not (cl-set-difference (process-list) before))
       (should-not (cl-set-difference (buffer-list) buffers))))))

(ert-deftest worktrunk-buffers-in-directory-edge-cases ()
  (worktrunk-e2e--with-repo
   (let ((link (worktrunk-e2e--worktree "link"))
         (repo default-directory))
     (make-symbolic-link (directory-file-name repo) link)
     (cl-flet ((matches (name)
                 (with-temp-buffer
                   (setq buffer-file-name name)
                   (prog1 (and (memq (current-buffer)
                                     (worktrunk--buffers-in-directory repo))
                               t)
                     (setq buffer-file-name nil)))))
       (should (matches (concat repo "note.txt")))
       (should (matches (concat link "/note.txt")))
       (should-not (matches (concat (directory-file-name repo) "-other/note.txt")))
       (should-not (matches (concat "/:" repo "note.txt")))
       (should-not (matches (concat "/ssh:example.invalid:" repo "note.txt")))
       (should-not (matches (concat repo "a\0b")))))))

;;; worktrunk-e2e-tests.el ends here
