;;; worktrunk-tests.el --- Test definitions for worktrunk  -*- lexical-binding: t; -*-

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

;; Test definitions for `worktrunk'.


;;; Code:

(require 'cl-lib)
(require 'cort)
(require 'json)
(require 'shell)
(require 'subr-x)
(require 'term)
(require 'worktrunk)

(defun worktrunk-test--cleanup-new-buffers (before)
  "Kill buffers created since BEFORE, excluding internal timers or messages."
  (dolist (buffer (cl-set-difference (buffer-list) before))
    (when (and (buffer-live-p buffer)
               (not (string-prefix-p " *" (buffer-name buffer)))
               (not (equal (buffer-name buffer) "*Messages*")))
      (when-let* ((proc (get-buffer-process buffer)))
        (set-process-query-on-exit-flag proc nil))
      (let ((kill-buffer-query-functions nil))
        (kill-buffer buffer)))))

(cort-deftest worktrunk/shell-command
  '((:string=
     (with-temp-buffer
       (call-process "sh" nil t nil "-c"
                     (worktrunk--shell-command
                      "printf" '("%s\\n" "foo bar" "topic/a'!$" "")))
       (buffer-string))
     "foo bar\ntopic/a'!$\n\n")))

(cort-deftest worktrunk/default-buffer-name
  '((:string=
     (worktrunk-default-buffer-name "switch")
     "*worktrunk switch*")
    (:string=
     (worktrunk-default-buffer-name "merge")
     "*worktrunk merge*")))

(cort-deftest worktrunk/list-entry
  '((:equal
     (let ((entry (worktrunk-list--entry
                   '((branch . "master")
                     (head (short_sha . "abc1234") (subject . "init"))
                     (worktree (path . "/tmp/foo") (current . t))))))
       (list entry
             (get-text-property 0 'face (aref (cadr entry) 1))))
     '((("master" . "/tmp/foo") ["master" "*" "" "" "init" "abc1234" "/tmp/foo"])
       worktrunk-current))
    (:equal
     (worktrunk-list--entry
      '((branch . "feature")
        (head (short_sha . "deadbee") (subject . "wip"))
        (worktree (path . "/tmp/feature") (current . :json-false))
        (default_branch (ahead . 2) (behind . 1))))
     '(("feature" . "/tmp/feature")
       ["feature" "" "" "+2/-1" "wip" "deadbee" "/tmp/feature"]))
    (:equal
     (let ((entry (worktrunk-list--entry '((branch) (head)))))
       (list entry
             (get-text-property 0 'face (aref (cadr entry) 2))))
     '(((nil) ["(no branch)" "" "No worktree" "" "" "" ""])
       worktrunk-status-prunable))
    (:equal
     (mapcar #'worktrunk-list--divergence
             '(((default_branch (ahead . 0) (behind . 0)))
               ((default_branch (ahead) (behind)))
               ((branch . "main"))))
     '("+0/-0" "" ""))
    (:equal
     (with-temp-buffer
       (worktrunk-list-mode)
       (mapcar #'car (append tabulated-list-format nil)))
     '("Branch" "Cur" "Status" "Ahead/Behind" "Message" "HEAD" "Path"))))

(cort-deftest worktrunk/known-backend-handlers
  '((:eq (fboundp 'worktrunk--run-shell) t)
    (:eq (fboundp 'worktrunk--run-term) t)
    (:eq (fboundp 'worktrunk--run-vterm) t)
    (:eq (fboundp 'worktrunk--run-eat) t)))

(defmacro worktrunk-test--with-wt (script &rest body)
  "Run BODY with a fake Worktrunk executable whose shell body is SCRIPT."
  (declare (indent 1))
  `(let* ((directory (make-temp-file "worktrunk-test " t))
          (default-directory (file-name-as-directory directory))
          (worktrunk-executable (expand-file-name "fake 'wt" directory)))
     (unwind-protect
         (progn
           (with-temp-file worktrunk-executable
             (insert "#!" (executable-find "sh") "\n" ,script "\n"))
           (set-file-modes worktrunk-executable #o700)
           ,@body)
       (delete-directory directory t))))

(cort-deftest worktrunk/path-and-executable-boundaries
  '((:equal
     (list (worktrunk--local-absolute-path-p "/tmp/repo")
           (worktrunk--local-absolute-path-p "~/repo")
           (worktrunk--local-absolute-path-p "relative/repo")
           (worktrunk--local-absolute-path-p "/ssh:example.invalid:/repo")
           (worktrunk--local-absolute-path-p "/:/ssh:example.invalid:/repo")
           (worktrunk--local-absolute-path-p "/:/tmp/repo")
           (worktrunk--local-absolute-path-p "/tmp/a\0b"))
     '(t nil nil nil nil nil nil))
    (:equal
     (worktrunk-test--with-wt "echo '{\"schema\":2,\"items\":[]}'"
       (let* ((home (make-temp-file "worktrunk-home-" t))
              (repo (expand-file-name "repo.gz" home))
              (process-environment (copy-sequence process-environment)))
         (unwind-protect
             (progn
               (make-directory repo t)
               (setenv "HOME" home)
               (list
                (let ((default-directory "~/repo.gz"))
                  (equal (worktrunk--current-directory)
                         (file-name-as-directory repo)))
                (let ((default-directory "~/repo.gz"))
                  (equal (worktrunk--worktrees) nil))
                (let ((default-directory (substring (file-name-as-directory repo) 0 -1)))
                  (equal (worktrunk--current-directory)
                         (file-name-as-directory repo)))
                (let ((default-directory "/:/tmp"))
                  (condition-case err
                      (worktrunk--current-directory)
                    (user-error (error-message-string err))))
                (let ((default-directory "/ssh:example.invalid:/repo"))
                  (condition-case err
                      (worktrunk--current-directory)
                    (user-error (error-message-string err))))))
           (delete-directory home t))))
     '(t t t
         "Worktrunk requires a local working directory"
         "Worktrunk requires a local working directory"))
    (:equal
     (let* ((dir (make-temp-file "worktrunk-exec-" t))
            (default-directory (file-name-as-directory dir))
            (local-wt (expand-file-name "wt" dir))
            (worktrunk-executable "wt")
            (exec-path (list "." "bin" "/nonexistent-worktrunk-dir")))
       (unwind-protect
           (progn
             (with-temp-file local-wt
               (insert "#!/bin/sh\nexit 0\n"))
             (set-file-modes local-wt #o700)
             (condition-case err
                 (worktrunk--executable)
               (user-error
                (and (string-match-p "https://worktrunk\\.dev"
                                     (error-message-string err))
                     t))))
         (delete-directory dir t)))
     t)
    (:equal
     (worktrunk-test--with-wt
         "printf '%s|%s|%s|%s' \"${WORKTRUNK_DIRECTIVE_CD_FILE:-unset}\" \"${WORKTRUNK_DIRECTIVE_EXEC_FILE:-unset}\" \"${CLICOLOR_FORCE:-unset}\" \"${NO_COLOR:-unset}\""
       (let ((process-environment (copy-sequence process-environment)))
         (setenv "WORKTRUNK_DIRECTIVE_CD_FILE" "/tmp/outer-cd")
         (setenv "WORKTRUNK_DIRECTIVE_EXEC_FILE" "/tmp/outer-exec")
         (setenv "CLICOLOR_FORCE" "1")
         (setenv "NO_COLOR" nil)
         (worktrunk--call "status")))
     "unset|unset|unset|1")))

(cort-deftest worktrunk/list-schemas
  '((:equal
     (worktrunk-test--with-wt
         "printf '%s\\n' 'warning on stderr' >&2
printf '%s\\n' '{\"schema\":2,\"items\":[{\"branch\":\"main\",\"head\":{\"short_sha\":\"abc1234\",\"subject\":\"init\"},\"worktree\":{\"path\":\"/tmp/a b\",\"current\":true}},{\"branch\":null,\"worktree\":{\"path\":\"/tmp/d\\ne\",\"detached\":true}}]}'"
       (mapcar #'worktrunk-list--entry (worktrunk--worktrees)))
     '((("main" . "/tmp/a b") ["main" "*" "" "" "init" "abc1234" "/tmp/a b"])
       ((nil . "/tmp/d\ne") ["(detached)" "" "" "" "" "" "/tmp/d e"])))
    (:equal
     (worktrunk-test--with-wt "echo '[{\"branch\":\"main\",\"path\":\"/tmp/a b\"}]'"
       (condition-case err
           (worktrunk--worktrees)
         (user-error (error-message-string err))))
     "Unsupported Worktrunk list JSON format (wt 0.84.0 or later is required)")
    (:equal
     ;; The user's [list] configuration cannot slow down or widen a query.
     (worktrunk-test--with-wt
         "printf '%s|' \"$*\" \"$WORKTRUNK_LIST__JSON_SCHEMA\" \"$WORKTRUNK_LIST__FULL\" \"$WORKTRUNK_LIST__BRANCHES\" \"$WORKTRUNK_LIST__REMOTES\" >> log
echo '{\"schema\":2,\"items\":[]}'"
       (let ((process-environment
              (append '("WORKTRUNK_LIST__FULL=true" "WORKTRUNK_LIST__JSON_SCHEMA=1")
                      process-environment)))
         (worktrunk--worktrees)
         (worktrunk--branch-names)
         (with-temp-buffer
           (insert-file-contents "log")
           (buffer-string))))
     "list --format=json|2|false|false|false|list --format=json --minimal|2|false|false|false|")
    (:equal
     (worktrunk-test--with-wt "echo '{\"schema\":2,\"items\":[]}'"
       (worktrunk--worktrees))
     nil)))

(cort-deftest worktrunk/list-status
  '((:equal
     (worktrunk-test--with-wt
         "echo '{\"schema\":2,\"items\":[{\"branch\":\"clean\",\"worktree\":{\"path\":\"/tmp/clean\",\"changes\":{\"staged\":false,\"modified\":false,\"untracked\":false,\"renamed\":false,\"deleted\":false,\"conflicted\":false}}},{\"branch\":null,\"worktree\":{\"path\":\"/tmp/detached\",\"changes\":{\"untracked\":true}}},{\"branch\":\"gone\",\"worktree\":{\"path\":\"/tmp/gone\",\"prunable\":{\"reason\":\"gone\"}}},{\"branch\":\"bare\",\"head\":null,\"worktree\":{\"path\":\"/tmp/bare\",\"changes\":null}},{\"branch\":\"no-tree\"}]}'"
       (mapcar (lambda (item)
                 (let ((cell (aref (cadr (worktrunk-list--entry item)) 2)))
                   (list (substring-no-properties cell)
                         (get-text-property 0 'face cell))))
               (worktrunk--worktrees)))
     '(("Clean" worktrunk-status-clean)
       ("Dirty" worktrunk-status-dirty)
       ("Prunable" worktrunk-status-prunable)
       ("" nil)
       ("No worktree" worktrunk-status-prunable)))
    (:equal
     (mapcar
      (lambda (worktree)
        (let ((status (worktrunk-list--status `((worktree . ,worktree)) "/tmp/a")))
          (list status (worktrunk-list--status-face status))))
      (let ((clean '((staged . :json-false) (modified . :json-false)
                     (untracked . :json-false) (renamed . :json-false)
                     (deleted . :json-false))))
        `(((changes . ((conflicted . t) ,@clean)) (operation . "rebase"))
          ((changes . ((conflicted . :json-false) ,@clean)) (operation . "rebase"))
          ((operation . "merge"))
          ((operation . "cherry_pick"))
          ((operation . "revert"))
          ((operation . "bisect") (locked (reason . "usb")))
          ((changes . ((conflicted . :json-false) ,@clean)) (locked (reason)))
          ((changes (renamed . t)) (locked (reason . "usb")))
          ((changes (renamed . t)))
          ((changes . ((conflicted) ,@clean))))))
     '(("Conflicted" worktrunk-status-conflicted)
       ("Rebasing" worktrunk-status-operation)
       ("Merging" worktrunk-status-operation)
       ("Cherry-picking" worktrunk-status-operation)
       ("Reverting" worktrunk-status-operation)
       ("Bisecting" worktrunk-status-operation)
       ("Locked" worktrunk-status-locked)
       ("Dirty, Locked" worktrunk-status-dirty)
       ("Dirty" worktrunk-status-dirty)
       ("" nil)))))

(cort-deftest worktrunk/remote-branch-completion
  '((:equal
     (worktrunk-test--with-wt
         "test \"$*\" = 'list --format=json --minimal --branches --remotes' || exit 9
echo '{\"schema\":2,\"items\":[{\"branch\":\"topic\",\"worktree\":{\"path\":\"/tmp/topic\",\"locked\":{\"reason\":\"usb\"}}},{\"branch\":\"topic\"},{\"branch\":\"topic\",\"remote\":\"origin\"},{\"branch\":\"topic\",\"remote\":\"upstream\"},{\"branch\":null}]}'"
       (let (captured-props captured-table)
         (cl-letf (((symbol-function 'completing-read)
                    (lambda (_prompt collection &rest _args)
                      (setq captured-table collection
                            captured-props completion-extra-properties)
                      (car collection))))
           (let ((picked (worktrunk--read-branch "Switch: " t t)))
             (list picked
                   captured-table
                   (funcall (plist-get captured-props :annotation-function) "topic")
                   (funcall (plist-get captured-props :annotation-function) "origin/topic"))))))
     '("topic"
       ("topic" "origin/topic" "upstream/topic")
       "  Locked  /tmp/topic"
       "  No worktree"))))

(cort-deftest worktrunk/invalid-list-json
  '((:equal
     (mapcar (lambda (script)
               (worktrunk-test--with-wt script
                 (let ((before (buffer-list)))
                   (unwind-protect
                       (condition-case err
                           (progn
                             (worktrunk-list)
                             '(unexpected-success nil))
                         (user-error
                          (list (string-prefix-p "Invalid Worktrunk"
                                                 (error-message-string err))
                                (cl-set-difference (buffer-list) before))))
                     (worktrunk-test--cleanup-new-buffers before)))))
             '("printf ''" "echo '{'" "echo '[] []'" "printf '\"\\\\377\"'"
               "echo '{\"schema\":2,\"items\":[null,2]}'"
               "echo '{\"schema\":2,\"items\":[{\"worktree\":{\"path\":\"relative\"}}]}'"
               "echo '{\"schema\":2,\"items\":[{\"worktree\":{\"path\":\"/ssh:example.invalid:/repo\"}}]}'"
               "echo '{\"schema\":2,\"items\":[{\"worktree\":{\"path\":\"/:/ssh:example.invalid:/repo\"}}]}'"))
     '((t nil) (t nil) (t nil) (t nil) (t nil) (t nil) (t nil) (t nil)))
    (:equal
     (worktrunk-test--with-wt "echo '{\"schema\":3,\"items\":[]}'"
       (condition-case err
           (worktrunk--worktrees)
         (user-error (error-message-string err))))
     "Unsupported Worktrunk list JSON format (wt 0.84.0 or later is required)")))

(cort-deftest worktrunk/list-failure
  '((:equal
     (worktrunk-test--with-wt "echo 'not a repository' >&2; exit 9"
       (let ((before (buffer-list)))
         (unwind-protect
             (condition-case err
                 (progn
                   (worktrunk-list)
                   '(unexpected-success nil))
               (user-error
                (list (error-message-string err)
                      (cl-set-difference (buffer-list) before))))
           (worktrunk-test--cleanup-new-buffers before))))
     '("Worktrunk list failed (exit 9): not a repository" nil))
    (:equal
     (worktrunk-test--with-wt "echo partial; echo failed >&2; exit 4"
       (condition-case err
           (worktrunk--worktrees)
         (user-error (error-message-string err))))
     "Worktrunk list failed (exit 4): partial\nfailed")
    (:equal
     (worktrunk-test--with-wt "exit 3"
       (condition-case err
           (worktrunk--worktrees)
         (user-error (error-message-string err))))
     "Worktrunk list failed (exit 3)")))

(cort-deftest worktrunk/argument-validation-and-subcommands
  '((:equal
     (let ((before (buffer-list)))
       (unwind-protect
           (list
            (condition-case e (worktrunk-switch "") (user-error (error-message-string e)))
            (condition-case e (worktrunk-switch nil) (user-error (error-message-string e)))
            (condition-case e (worktrunk-switch 'sym) (user-error (error-message-string e)))
            (condition-case e (worktrunk-switch "a\0b") (user-error (error-message-string e)))
            (condition-case e (worktrunk-switch "-x") (user-error (error-message-string e)))
            (condition-case e (worktrunk-switch "--execute=sh") (user-error (error-message-string e)))
            (condition-case e (worktrunk-switch "-" t) (user-error (error-message-string e)))
            (condition-case e (worktrunk-switch "feat" t "") (user-error (error-message-string e)))
            (condition-case e (worktrunk-switch "feat" t "a\0b") (user-error (error-message-string e)))
            (condition-case e (worktrunk-remove "") (user-error (error-message-string e)))
            (condition-case e (worktrunk-remove nil) (user-error (error-message-string e)))
            (condition-case e (worktrunk-remove "a\0b") (user-error (error-message-string e)))
            (condition-case e (worktrunk-merge "") (user-error (error-message-string e)))
            (condition-case e (worktrunk-merge "a\0b") (user-error (error-message-string e)))
            (cl-set-difference (buffer-list) before))
         (worktrunk-test--cleanup-new-buffers before)))
     '("A branch or worktree path is required"
       "A branch or worktree path is required"
       "A branch or worktree path is required"
       "A branch or worktree path is required"
       "Invalid branch or worktree path: -x"
       "Invalid branch or worktree path: --execute=sh"
       "Invalid branch or worktree path: -"
       "Base branch must be a nonempty string"
       "Base branch must be a nonempty string"
       "A branch or worktree path is required"
       "A branch or worktree path is required"
       "A branch or worktree path is required"
       "Target branch must be a nonempty string"
       "Target branch must be a nonempty string"
       nil))
    (:equal
     (let (calls)
       (cl-letf (((symbol-function 'worktrunk--run-in-terminal)
                  (lambda (&rest args)
                    (push args calls)
                    nil))
                 ((symbol-function 'worktrunk--resolve-removed-path)
                  (lambda (_target) nil)))
         (worktrunk-switch "-")
         (worktrunk-switch "topic" t)
         (worktrunk-create "topic" "main")
         (worktrunk-remove "topic")
         (worktrunk-remove "-weird" t)
         (worktrunk-merge)
         (worktrunk-merge "main")
         (worktrunk-step-commit)
         (worktrunk-step-squash)
         (worktrunk-step-rebase)
         (worktrunk-step-push)
         (nreverse calls)))
     '(("switch" "-")
       ("switch" "--create" "topic")
       ("switch" "--create" "--base=main" "topic")
       ("remove" "--foreground" "--" "topic")
       ("remove" "--force" "--foreground" "--" "-weird")
       ("merge")
       ("merge" "--" "main")
       ("step" "commit")
       ("step" "squash")
       ("step" "rebase")
       ("step" "push")))))

(defun worktrunk-test--wait (process)
  "Wait for PROCESS to exit, failing if the fixture hangs."
  (let ((deadline (+ (float-time) 5)))
    (while (and (process-live-p process) (< (float-time) deadline))
      (accept-process-output process 0.05))
    (when (process-live-p process)
      (error "Worktrunk test process did not finish"))
    (accept-process-output process 0.05)))

(defun worktrunk-test--switch (backend &optional suffix dir-name)
  "Exercise the switch callback and argument passing for BACKEND.
Optional SUFFIX is appended to the directive path; DIR-NAME overrides
the target directory name."
  (worktrunk-test--with-wt
      (concat
       "printf '%s' \"$2\" > branch\n"
       "printf '%s' \"$WORKTRUNK_DIRECTIVE_CD_FILE\" > directive\n"
       "printf '%s" (or suffix "") "' \"$PWD/" (or dir-name "target with spaces")
       "\" > \"$WORKTRUNK_DIRECTIVE_CD_FILE\"")
    (let* ((worktrunk-terminal-backend backend)
           (branch "feat/a'!$")
           (destination (expand-file-name (or dir-name "target with spaces")))
           (directive-log (expand-file-name "directive"))
           (branch-log (expand-file-name "branch"))
           (before (buffer-list))
           terminal)
      (make-directory destination)
      (unwind-protect
          (save-window-excursion
            (setq terminal (worktrunk-switch branch))
            (when-let* ((process (or (get-buffer-process terminal)
                                     (and (buffer-live-p terminal)
                                          (buffer-local-value 'worktrunk--last-process terminal)))))
              (worktrunk-test--wait process))
            (let ((dired-buffer (window-buffer (selected-window))))
              (list (buffer-live-p terminal)
                    (buffer-local-value 'major-mode dired-buffer)
                    (equal (buffer-local-value 'default-directory terminal)
                           (file-name-as-directory destination))
                    (with-temp-buffer
                      (insert-file-contents branch-log)
                      (buffer-string))
                    (with-temp-buffer
                      (insert-file-contents directive-log)
                      (let ((p (buffer-string)))
                        (and (worktrunk--local-absolute-path-p p)
                             (not (file-exists-p p))))))))
        (worktrunk-test--cleanup-new-buffers before)))))

(cort-deftest worktrunk/terminal-switch
  '((:equal (worktrunk-test--switch 'shell) '(t dired-mode t "feat/a'!$" t))
    (:equal (worktrunk-test--switch 'term) '(t dired-mode t "feat/a'!$" t))
    (:equal (worktrunk-test--switch 'shell "\\n") '(t dired-mode t "feat/a'!$" t))
    (:equal (worktrunk-test--switch 'shell "\\r\\n" "日本語 worktree")
            '(t dired-mode t "feat/a'!$" t))))

(cort-deftest worktrunk/vterm-and-eat-backends
  '((:equal
     (worktrunk-test--with-wt "exit 0"
       (let ((before (buffer-list)))
         (unwind-protect
             (list
              (let ((worktrunk-terminal-backend 'unknown-backend))
                (condition-case err
                    (worktrunk-step-commit)
                  (user-error (error-message-string err))))
              (let ((worktrunk-terminal-backend 'vterm)
                    (features (remq 'vterm (copy-sequence features))))
                (cl-letf (((symbol-function 'require)
                           (lambda (feat &optional _filename noerror)
                             (if (memq feat '(vterm eat))
                                 (unless noerror (error "Missing %s" feat))
                               (funcall (symbol-function 'featurep) feat)))))
                  (condition-case err
                      (worktrunk-step-commit)
                    (user-error (error-message-string err)))))
              (let ((worktrunk-terminal-backend 'eat)
                    (features (remq 'eat (copy-sequence features))))
                (cl-letf (((symbol-function 'require)
                           (lambda (feat &optional _filename noerror)
                             (if (memq feat '(vterm eat))
                                 (unless noerror (error "Missing %s" feat))
                               (funcall (symbol-function 'featurep) feat)))))
                  (condition-case err
                      (worktrunk-step-commit)
                    (user-error (error-message-string err)))))
              (cl-set-difference (buffer-list) before))
           (worktrunk-test--cleanup-new-buffers before))))
     (list (format-message "Unknown `worktrunk-terminal-backend': unknown-backend")
           (format-message "Package `vterm' is not available")
           (format-message "Package `eat' is not available")
           nil))
    (:equal
     ;; Simulate vterm with global `vterm-kill-buffer-on-exit' = t and an
     ;; async sentinel that kills the buffer when `vterm-kill-buffer-on-exit'
     ;; is non-nil at exit time (`BC-01').
     (progn
       (setq-default vterm-kill-buffer-on-exit t)
       (unwind-protect
           (cl-letf (((symbol-function 'require)
                      (lambda (feat &rest _args)
                        (if (eq feat 'vterm) 'vterm t)))
                     ((symbol-function 'vterm-mode)
                      (lambda ()
                        (kill-all-local-variables)
                        (setq major-mode 'vterm-mode)
                        (let ((proc (start-process "vterm" (current-buffer)
                                                   "sh" "-c"
                                                   (concat "sleep 0.05; " vterm-shell))))
                          (set-process-sentinel
                           proc
                           (lambda (p _ev)
                             (when (memq (process-status p) '(exit signal))
                               (let ((buf (process-buffer p)))
                                 (when (buffer-live-p buf)
                                   (with-current-buffer buf
                                     (when vterm-kill-buffer-on-exit
                                       (kill-buffer buf))))))))))))
             (worktrunk-test--switch 'vterm "\\n"))
         (setq-default vterm-kill-buffer-on-exit nil)))
     '(t dired-mode t "feat/a'!$" t))
    (:equal
     ;; Simulate eat with a path containing `=' (`SEC-01') and global
     ;; `eat-kill-buffer-on-exit' = t (`BC-01').
     (let* ((dir (make-temp-file "worktrunk-eat=1-" t))
            (default-directory (file-name-as-directory dir))
            (worktrunk-executable (expand-file-name "wt=bin" dir))
            (destination (expand-file-name "dest" dir))
            (before (buffer-list))
            recorded-cmd recorded-args terminal)
       (setq-default eat-kill-buffer-on-exit t)
       (unwind-protect
           (progn
             (make-directory destination)
             (with-temp-file worktrunk-executable
               (insert "#!" (executable-find "sh") "\n"
                       "sleep 0.05\n"
                       "printf '%s\\n' \"$PWD/dest\" > \"$WORKTRUNK_DIRECTIVE_CD_FILE\"\n"))
             (set-file-modes worktrunk-executable #o700)
             (cl-letf (((symbol-function 'require)
                        (lambda (feat &rest _args)
                          (if (eq feat 'eat) 'eat t)))
                       ((symbol-function 'eat-mode)
                        (lambda ()
                          (kill-all-local-variables)
                          (setq major-mode 'eat-mode)))
                       ((symbol-function 'eat-exec)
                        (lambda (buffer name command _startfile switches)
                          (setq recorded-cmd command
                                recorded-args switches)
                          (let ((proc (apply #'start-process name buffer command switches)))
                            (set-process-sentinel
                             proc
                             (lambda (p _ev)
                               (when (memq (process-status p) '(exit signal))
                                 (let ((buf (process-buffer p)))
                                   (when (buffer-live-p buf)
                                     (with-current-buffer buf
                                       (when eat-kill-buffer-on-exit
                                         (kill-buffer buf))))))))))))
               (save-window-excursion
                 (let ((worktrunk-terminal-backend 'eat))
                   (setq terminal (worktrunk-switch "topic"))
                   (when-let* ((proc (get-buffer-process terminal)))
                     (worktrunk-test--wait proc))
                   (list (equal recorded-cmd worktrunk-executable)
                         recorded-args
                         (buffer-live-p terminal)
                         (buffer-local-value 'major-mode
                                             (window-buffer (selected-window))))))))
         (setq-default eat-kill-buffer-on-exit nil)
         (worktrunk-test--cleanup-new-buffers before)
         (delete-directory dir t)))
     '(t ("switch" "topic") t dired-mode))))

(defun worktrunk-test--switch-during-hook (backend hook)
  "Run the switch test with BACKEND, allowing HOOK to drain the process."
  (let ((ran nil))
    (cl-progv (list hook)
        (list (list (lambda ()
                      (setq ran t)
                      (when-let* ((process (get-buffer-process (current-buffer))))
                        (worktrunk-test--wait process)))))
      (let ((result (worktrunk-test--switch backend)))
        (cons ran result)))))

(cort-deftest worktrunk/fast-terminal-exit
  '((:equal
     (worktrunk-test--switch-during-hook 'shell 'shell-mode-hook)
     '(t t dired-mode t "feat/a'!$" t))
    (:equal
     (worktrunk-test--switch-during-hook 'shell 'comint-exec-hook)
     '(t t dired-mode t "feat/a'!$" t))
    (:equal
     (worktrunk-test--switch-during-hook 'term 'term-mode-hook)
     '(t t dired-mode t "feat/a'!$" t))))

(cort-deftest worktrunk/terminal-edge-cases
  '((:equal
     ;; Process finishes inside handler BEFORE `set-process-sentinel' (`SEC-04').
     (worktrunk-test--with-wt
         "printf '%s\\n' \"$PWD/dest\" > \"$WORKTRUNK_DIRECTIVE_CD_FILE\""
       (let ((destination (expand-file-name "dest"))
             (before (buffer-list))
             terminal)
         (make-directory destination)
         (unwind-protect
             (let ((orig-shell (symbol-function 'worktrunk--run-shell)))
               (cl-letf (((symbol-function 'worktrunk--run-shell)
                          (lambda (buffer program args)
                            (funcall orig-shell buffer program args)
                            (when-let* ((proc (get-buffer-process buffer)))
                              (worktrunk-test--wait proc)))))
                 (save-window-excursion
                   (let ((worktrunk-terminal-backend 'shell))
                     (setq terminal (worktrunk-switch "topic"))
                     (list (buffer-live-p terminal)
                           (null worktrunk--active-directives)
                           (equal (buffer-local-value 'default-directory terminal)
                                  (file-name-as-directory destination))
                           (buffer-local-value 'major-mode
                                               (window-buffer (selected-window))))))))
           (worktrunk-test--cleanup-new-buffers before))))
     '(t t t dired-mode))
    (:equal
     ;; Error inside `shell-mode-hook' cleans up buffer and directive (`SEC-04').
     (worktrunk-test--with-wt "exec sleep 10"
       (let ((before (buffer-list))
             (shell-mode-hook (list (lambda () (error "Hook boom")))))
         (unwind-protect
             (let ((err-msg (condition-case err
                                (let ((worktrunk-terminal-backend 'shell))
                                  (worktrunk-switch "topic"))
                              (error (error-message-string err)))))
               (list err-msg
                     (null worktrunk--active-directives)
                     (cl-set-difference (buffer-list) before)))
           (worktrunk-test--cleanup-new-buffers before))))
     '("Hook boom" t nil))
    (:equal
     ;; Non-zero exit ignores written directive, deletes temp file, keeps buffer (`TEST-04').
     (worktrunk-test--with-wt
         "printf '%s' \"$WORKTRUNK_DIRECTIVE_CD_FILE\" > directive.tmp
mv directive.tmp directive
printf '%s\\n' \"$PWD/dest\" > \"$WORKTRUNK_DIRECTIVE_CD_FILE\"
echo 'hook failed' >&2
exit 2"
       (let ((destination (expand-file-name "dest"))
             (orig-dir default-directory)
             (before (buffer-list))
             terminal)
         (make-directory destination)
         (unwind-protect
             (save-window-excursion
               (let ((worktrunk-terminal-backend 'shell))
                 (setq terminal (worktrunk-switch "topic"))
                 (when-let* ((proc (get-buffer-process terminal)))
                   (worktrunk-test--wait proc))
                 (let ((dpath (with-temp-buffer
                                (insert-file-contents (expand-file-name "directive"))
                                (buffer-string))))
                   (list (buffer-live-p terminal)
                         (eq (window-buffer (selected-window)) terminal)
                         (equal (buffer-local-value 'default-directory terminal)
                                orig-dir)
                         (and (worktrunk--local-absolute-path-p dpath)
                              (not (file-exists-p dpath)))))))
           (worktrunk-test--cleanup-new-buffers before))))
     '(t t t t))
    (:equal
     ;; Unselected window and dedicated window suppress Dired hijack (`BC-04`, `TEST-04').
     (worktrunk-test--with-wt
         "sleep 0.1
printf '%s\\n' \"$PWD/dest\" > \"$WORKTRUNK_DIRECTIVE_CD_FILE\""
       (let ((destination (expand-file-name "dest"))
             (before (buffer-list))
             (inhibit-message t)
             other-buf terminal1 terminal2 unselected-message)
         (make-directory destination)
         (unwind-protect
             (save-window-excursion
               (setq other-buf (generate-new-buffer "*worktrunk-other*"))
               (let ((worktrunk-terminal-backend 'shell))
                 (setq terminal1 (worktrunk-switch "topic"))
                 (switch-to-buffer other-buf)
                 (when-let* ((proc (get-buffer-process terminal1)))
                   (worktrunk-test--wait proc))
                 (setq unselected-message
                       (with-current-buffer "*Messages*"
                         (save-excursion
                           (goto-char (point-max))
                           (and (search-backward
                                 (concat "Worktrunk switched to " destination) nil t)
                                t))))
                 (let ((unselected-ok
                        (and (eq (window-buffer (selected-window)) other-buf)
                             (equal (buffer-local-value 'default-directory terminal1)
                                    (file-name-as-directory destination)))))
                   (setq terminal2 (worktrunk-switch "topic"))
                   (set-window-dedicated-p (selected-window) t)
                   (unwind-protect
                       (when-let* ((proc (get-buffer-process terminal2)))
                         (worktrunk-test--wait proc))
                     (set-window-dedicated-p (selected-window) nil))
                   (list unselected-ok
                         unselected-message
                         (eq (window-buffer (selected-window)) terminal2)
                         (equal (buffer-local-value 'default-directory terminal2)
                                (file-name-as-directory destination))))))
           (worktrunk-test--cleanup-new-buffers before))))
     '(t t t t))
    (:equal
     ;; Non-empty invalid directive emits warning message (`BC-04`).
     (worktrunk-test--with-wt
         "printf '%s\\n' '/nonexistent-worktrunk-target-dir' > \"$WORKTRUNK_DIRECTIVE_CD_FILE\""
       (let ((before (buffer-list))
             messages terminal)
         (unwind-protect
             (cl-letf (((symbol-function 'message)
                        (lambda (fmt &rest args)
                          (push (apply #'format fmt args) messages))))
               (save-window-excursion
                 (let ((worktrunk-terminal-backend 'shell))
                   (setq terminal (worktrunk-switch "topic"))
                   (when-let* ((proc (get-buffer-process terminal)))
                     (worktrunk-test--wait proc))
                   (seq-some (lambda (m)
                               (and (string-match-p
                                     "Ignoring invalid Worktrunk directory change: /nonexistent-worktrunk-target-dir"
                                     m)
                                    t))
                             messages))))
           (worktrunk-test--cleanup-new-buffers before))))
     t)))

(cort-deftest worktrunk/after-switch-function
  '((:equal
     (mapcar
      (lambda (make-function)
        (worktrunk-test--with-wt
            "printf '%s\\n' \"$PWD/dest\" > \"$WORKTRUNK_DIRECTIVE_CD_FILE\""
          (let* ((destination (expand-file-name "dest"))
                 (before (buffer-list))
                 (worktrunk-terminal-backend 'shell)
                 called messages terminal
                 (worktrunk-after-switch-function
                  (funcall make-function (lambda (dir) (setq called dir)))))
            (make-directory destination)
            (unwind-protect
                (cl-letf (((symbol-function 'message)
                           (lambda (fmt &rest args)
                             (push (apply #'format fmt args) messages))))
                  (save-window-excursion
                    (setq terminal (worktrunk-switch "topic"))
                    (when-let* ((proc (get-buffer-process terminal)))
                      (worktrunk-test--wait proc))
                    (list (equal called destination)
                          (eq (window-buffer (selected-window)) terminal)
                          (equal (buffer-local-value 'default-directory terminal)
                                 (file-name-as-directory destination))
                          (mapcar (lambda (text)
                                    (replace-regexp-in-string
                                     (regexp-quote destination) "DEST" text t t))
                                  messages))))
              (worktrunk-test--cleanup-new-buffers before)))))
      (list #'identity
            #'ignore
            (lambda (_record) (lambda (_dir) (error "Boom")))))
     '((t t t nil)
       (nil t t ("Worktrunk switched to DEST"))
       (nil t t ("Could not open Worktrunk directory DEST: Boom"))))))

(cort-deftest worktrunk/remove-confirmation
  '((:equal
     (mapcar
      (lambda (case)
        (let ((current-prefix-arg (car case))
              prompts calls)
          (cl-letf (((symbol-function 'worktrunk--read-branch)
                     (lambda (&rest _args) "topic"))
                    ((symbol-function 'worktrunk--resolve-removed-path) #'ignore)
                    ((symbol-function 'yes-or-no-p)
                     (lambda (prompt) (push prompt prompts) (cdr case)))
                    ((symbol-function 'worktrunk--run-in-terminal)
                     (lambda (&rest args) (push args calls))))
            (list (condition-case err
                      (progn (call-interactively #'worktrunk-remove) nil)
                    (user-error (error-message-string err)))
                  prompts calls))))
      '((nil . nil) ((4) . t) ((4) . nil)))
     '((nil nil (("remove" "--foreground" "--" "topic")))
       (nil ("Force remove worktree for `topic'? ")
            (("remove" "--force" "--foreground" "--" "topic")))
       ("Removal canceled" ("Force remove worktree for `topic'? ") nil)))))

(cort-deftest worktrunk/step-diff
  '((:equal
     (worktrunk-test--with-wt
         "test \"$*\" = 'step diff' || exit 9
printf 'diff --git a/a.txt b/a.txt\\n--- a/a.txt\\n+++ b/a.txt\\n@@ -1 +1 @@\\n-old\\n+new\\n'"
       (let ((before (buffer-list)))
         (unwind-protect
             (save-window-excursion
               (let ((buf (worktrunk-step-diff)))
                 (with-current-buffer buf
                   (list (buffer-name buf)
                         major-mode
                         buffer-read-only
                         (string-prefix-p "diff --git" (buffer-string))))))
           (worktrunk-test--cleanup-new-buffers before))))
     '("*worktrunk diff*" diff-mode t t))
    (:equal
     (worktrunk-test--with-wt "printf '   \\n'"
       (let ((before (buffer-list))
             notices)
         (unwind-protect
             (cl-letf (((symbol-function 'message)
                        (lambda (fmt &rest args)
                          (push (apply #'format fmt args) notices))))
               (list (worktrunk-step-diff)
                     (car notices)
                     (cl-set-difference (buffer-list) before)))
           (worktrunk-test--cleanup-new-buffers before))))
     '(nil "No Worktrunk diff changes" nil))))

(cort-deftest worktrunk/list-stale-and-prunable
  '((:equal
     (let ((path (make-temp-file "worktrunk-stale " t)))
       (unwind-protect
           (with-temp-buffer
             (worktrunk-list-mode)
             (setq tabulated-list-entries
                   (list (worktrunk-list--entry
                          `((branch . "topic") (worktree (path . ,path))))))
             (tabulated-list-print)
             (goto-char (point-min))
             (let ((target (worktrunk-list--current-target)))
               (delete-directory path)
               (cons (equal target path)
                     (mapcar (lambda (action)
                               (condition-case err
                                   (funcall action)
                                 (user-error (error-message-string err))))
                             '(worktrunk-list--current-target
                               worktrunk-list-find-file
                               worktrunk-list-copy-path
                               worktrunk-list-remove)))))
         (when (file-directory-p path) (delete-directory path))))
     '(t "Worktree moved or removed (press g to refresh)"
         "Worktree moved or removed (press g to refresh)"
         "Worktree moved or removed (press g to refresh)"
         "Worktree moved or removed (press g to refresh)"))
    (:equal
     ;; Prunable rows can be removed via `D` and `C-u D` (`BC-02`).
     (let ((repo (make-temp-file "worktrunk-repo-" t))
           calls prompts)
       (unwind-protect
           (with-temp-buffer
             (worktrunk-list-mode)
             (setq default-directory (file-name-as-directory repo)
                   worktrunk-list--directories (list (file-name-as-directory repo))
                   tabulated-list-entries
                   (list (worktrunk-list--entry
                          '((branch . "gone-branch")
                            (worktree (path . "/tmp/nonexistent-prunable-wt")
                                      (prunable (reason . "gone")))))))
             (tabulated-list-print)
             (goto-char (point-min))
             (cl-letf (((symbol-function 'yes-or-no-p)
                        (lambda (prompt)
                          (push prompt prompts)
                          t))
                       ((symbol-function 'worktrunk--run-in-terminal)
                        (lambda (&rest args)
                          (push args calls)
                          nil)))
               (worktrunk-list-remove nil)
               (let ((current-prefix-arg '(4)))
                 (call-interactively #'worktrunk-list-remove))
               (list (nreverse calls)
                     (nreverse prompts))))
         (delete-directory repo t)))
     '((("remove" "--foreground" "--" "gone-branch")
        ("remove" "--force" "--foreground" "--" "gone-branch"))
       ("Remove worktree for `gone-branch'? "
        "Force remove worktree for `gone-branch'? ")))))

(cort-deftest worktrunk/terminal-cancel
  '((:equal
     (worktrunk-test--with-wt
         "printf '%s' \"$WORKTRUNK_DIRECTIVE_CD_FILE\" > directive.tmp
mv directive.tmp directive
exec sleep 20"
       (let ((worktrunk-terminal-backend 'shell)
             (log (expand-file-name "directive"))
             (before (buffer-list)))
         (unwind-protect
             (save-window-excursion
               (let* ((terminal (worktrunk-switch "topic"))
                      (process (get-buffer-process terminal)))
                 (let ((deadline (+ (float-time) 5)))
                   (while (and (not (file-exists-p log))
                               (< (float-time) deadline))
                     (accept-process-output process 0.05)))
                 (set-process-query-on-exit-flag process nil)
                 (kill-buffer terminal)
                 (let ((directive-path (with-temp-buffer
                                         (insert-file-contents log)
                                         (buffer-string))))
                   (list (process-live-p process)
                         (worktrunk--local-absolute-path-p directive-path)
                         (file-exists-p directive-path)
                         (null worktrunk--active-directives)))))
           (worktrunk-test--cleanup-new-buffers before))))
     '(nil t nil t))))

(defun worktrunk-test--git (&rest args)
  "Run fixture setup ARGS through Git without system or user configuration."
  (with-temp-buffer
    (unless (eq 0 (apply #'call-process "git" nil t nil
                         "-c" "core.hooksPath=/dev/null"
                         "-c" "user.name=Fixture"
                         "-c" "user.email=fixture@example.invalid"
                         "-c" "commit.gpgsign=false" args))
      (error "Could not set up Git fixture: %s" (buffer-string)))))

(defun worktrunk-test--list-workflow ()
  "Exercise list reuse, revert, auto-refresh, and removed-worktree buffer cleanup."
  (worktrunk-test--with-wt
      "git rev-parse --is-inside-work-tree >/dev/null || exit 9
case \"$1\" in
  list) cat \"$WORKTRUNK_TEST_ROOT/list.json\" ;;
  switch)
    printf '%s\\n%s' \"$PWD\" \"$2\" > \"$WORKTRUNK_TEST_ROOT/switch-log\"
    printf '%s\\n' \"$2\" > \"$WORKTRUNK_DIRECTIVE_CD_FILE\" ;;
  remove)
    rm -rf \"$4\"
    cat \"$WORKTRUNK_TEST_ROOT/list-after-remove.json\" > \"$WORKTRUNK_TEST_ROOT/list.json\" ;;
  *) exit 10 ;;
esac"
    (let* ((process-environment (copy-sequence process-environment))
           (root default-directory)
           (origin (expand-file-name "former worktree" root))
           (origin-sub (expand-file-name "sub/dir" origin))
           (destination (expand-file-name "detached 'with spaces " root))
           (visited-file (expand-file-name "note.txt" origin))
           (worktrunk-terminal-backend 'shell)
           (kill-ring nil)
           (kill-ring-yank-pointer nil)
           (interprogram-cut-function nil)
           (before (buffer-list))
           list-buffer same-window reused-from-sub reused-from-other
           visiting-buf closed-after-remove auto-refreshed-count
           revert-refreshed-ok terminal remove-terminal)
      (dolist (var '("GIT_DIR" "GIT_WORK_TREE" "GIT_COMMON_DIR" "GIT_INDEX_FILE"
                     "GIT_CONFIG" "GIT_CONFIG_PARAMETERS"))
        (setenv var nil))
      (setenv "GIT_CONFIG_GLOBAL" "/dev/null")
      (setenv "GIT_CONFIG_NOSYSTEM" "1")
      (setenv "GIT_CONFIG_COUNT" "0")
      (setenv "WORKTRUNK_TEST_ROOT" root)
      (worktrunk-test--git "init" "--quiet" "--template=")
      (worktrunk-test--git "commit" "--quiet" "--allow-empty" "-m" "Fixture")
      (worktrunk-test--git "worktree" "add" "--quiet" "--detach" origin)
      (worktrunk-test--git "worktree" "add" "--quiet" "--detach" destination)
      (make-directory origin-sub t)
      (with-temp-file visited-file
        (insert "hello\n"))
      (with-temp-file (expand-file-name "list.json" root)
        (insert (json-encode
                 `((schema . 2)
                   (items . [((worktree (path . ,origin) (main . t))
                              (branch . "main"))
                             ((worktree (path . ,destination))
                              (branch . nil))])))))
      (with-temp-file (expand-file-name "list-after-remove.json" root)
        (insert (json-encode
                 `((schema . 2)
                   (items . [((worktree (path . ,destination) (main . t))
                              (branch . nil))])))))
      (unwind-protect
          (save-window-excursion
            (setq visiting-buf (find-file-noselect visited-file))
            (delete-other-windows)
            (let ((default-directory (file-name-as-directory origin)))
              (worktrunk-list)
              (setq list-buffer (current-buffer)
                    same-window (and (eq (window-buffer (selected-window)) list-buffer)
                                     (one-window-p))))
            ;; Reopening from a subdirectory or sibling worktree reuses the buffer (`BC-03`).
            (let ((default-directory (file-name-as-directory origin-sub)))
              (worktrunk-list)
              (setq reused-from-sub (eq (current-buffer) list-buffer)))
            (let ((default-directory (file-name-as-directory destination)))
              (worktrunk-list)
              (setq reused-from-other (eq (current-buffer) list-buffer)))
            ;; `revert-buffer' invokes `worktrunk-list-refresh' (`CQ-02`).
            (with-current-buffer list-buffer
              (setq revert-refreshed-ok
                    (eq revert-buffer-function #'worktrunk-list-refresh))
              (revert-buffer nil t))
            ;; Remove `origin` from the list, checking auto-refresh & buffer close prompt (`GN-04`, `GN-06`).
            (let (scheduled-fn scheduled-args)
              (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_p) t))
                        ((symbol-function 'run-at-time)
                         (lambda (_time _repeat fn &rest args)
                           (setq scheduled-fn fn
                                 scheduled-args args)
                           nil)))
                (with-current-buffer list-buffer
                  (goto-char (point-min))
                  (setq remove-terminal (worktrunk-list-remove nil)))
                (when-let* ((proc (get-buffer-process remove-terminal)))
                  (worktrunk-test--wait proc))
                (when scheduled-fn
                  (apply scheduled-fn scheduled-args))))
            (setq closed-after-remove (not (buffer-live-p visiting-buf)))
            (with-current-buffer list-buffer
              (setq auto-refreshed-count (length tabulated-list-entries))
              (goto-char (point-min))
              (call-interactively (key-binding (kbd "w")))
              (setq terminal (worktrunk-list-switch)))
            (when-let* ((process (get-buffer-process terminal)))
              (worktrunk-test--wait process))
            (let ((mode (buffer-local-value
                         'major-mode (window-buffer (selected-window)))))
              (with-current-buffer list-buffer
                (list same-window
                      reused-from-sub
                      reused-from-other
                      revert-refreshed-ok
                      closed-after-remove
                      auto-refreshed-count
                      (equal (car kill-ring) destination)
                      mode
                      (equal default-directory (file-name-as-directory destination))
                      (with-temp-buffer
                        (insert-file-contents (expand-file-name "switch-log" root))
                        (equal (buffer-string)
                               (concat destination "\n" destination)))))))
        (worktrunk-test--cleanup-new-buffers before)))))

(cort-deftest worktrunk/list-workflow
  '((:equal (worktrunk-test--list-workflow) '(t t t t t 1 t dired-mode t t))))

(cort-deftest worktrunk/list-all-worktrees-gone
  '((:equal
     (let ((gone (make-temp-file "worktrunk-gone-" t)))
       (delete-directory gone t)
       (with-temp-buffer
         (worktrunk-list-mode)
         (setq default-directory (file-name-as-directory gone)
               worktrunk-list--directories (list (file-name-as-directory gone)))
         (condition-case err
             (worktrunk-list-refresh)
           (user-error (error-message-string err)))))
     "No listed worktree directory remains; reopen the list from the repository")))

(cort-deftest worktrunk/list-commands
  '((:equal
     (let* ((repo (make-temp-file "worktrunk-list-cmd-" t))
            (wt-dir (expand-file-name "feat-wt" repo))
            (before (buffer-list))
            calls dired-buf)
       (unwind-protect
           (save-window-excursion
             (make-directory wt-dir t)
             (with-temp-buffer
               (worktrunk-list-mode)
               (setq default-directory (file-name-as-directory repo)
                     worktrunk-list--directories (list (file-name-as-directory repo))
                     tabulated-list-entries
                     (list (worktrunk-list--entry
                            `((branch . "feat")
                              (worktree (path . ,wt-dir))))
                           (worktrunk-list--entry
                            '((branch . "branch-only")))))
               (tabulated-list-print)
               (goto-char (point-min))
               ;; Row 1 has a path: `RET' opens Dired, `m' runs `worktrunk-merge' in wt-dir.
               (save-current-buffer
                 (worktrunk-list-find-file))
               (setq dired-buf (window-buffer (selected-window)))
               (let ((dired-ok (eq (buffer-local-value 'major-mode dired-buf) 'dired-mode)))
                 (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_p) t))
                           ((symbol-function 'read-string) (lambda (_p) "new-feat"))
                           ((symbol-function 'worktrunk--read-branch)
                            (lambda (_p &rest _a) ""))
                           ((symbol-function 'worktrunk--run-in-terminal)
                            (lambda (&rest args)
                              (push (cons default-directory args) calls)
                              nil)))
                   (goto-char (point-min))
                   (worktrunk-list-merge)
                   (worktrunk-list-create)
                   ;; Row 2 has no path: `RET' falls back to `worktrunk-list-switch'.
                   (forward-line 1)
                   (worktrunk-list-find-file)
                   (list dired-ok
                         (equal (nreverse calls)
                                (list (list (file-name-as-directory wt-dir) "merge")
                                      (list (file-name-as-directory repo)
                                            "switch" "--create" "new-feat")
                                      (list (file-name-as-directory repo)
                                            "switch" "branch-only"))))))))
         (worktrunk-test--cleanup-new-buffers before)
         (delete-directory repo t)))
     '(t t))))

;;; worktrunk-tests.el ends here
