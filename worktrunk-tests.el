;;; worktrunk-tests.el --- Test definitions for worktrunk  -*- lexical-binding: t; -*-

;; Copyright (C) 2024  Naoya Yamashita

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
(require 'worktrunk)
(require 'shell)
(require 'term)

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
     (worktrunk-list--entry
      '((branch . "master")
        (path . "/tmp/foo")
        (commit (short_sha . "abc1234") (message . "init"))
        (is_current . t)))
     '(("master" . "/tmp/foo") ["master" "*" "" "abc1234" "/tmp/foo" "init"]))
    (:equal
     (worktrunk-list--entry
      '((branch . "feature")
        (path . "/tmp/feature")
        (commit (short_sha . "deadbee") (message . "wip"))
        (is_current . :json-false)))
     '(("feature" . "/tmp/feature") ["feature" "" "" "deadbee" "/tmp/feature" "wip"]))
    (:equal
     (worktrunk-list--entry
      '((branch)
        (path)
        (commit)
        (is_current . :json-false)))
     '((nil) ["(no branch)" "" "No worktree" "" "" ""]))))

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

(cort-deftest worktrunk/list-schemas
  '((:equal
     (worktrunk-test--with-wt
         "printf '%s\\n' 'warning on stderr' >&2
printf '%s\\n' '{\"schema\":2,\"items\":[{\"branch\":\"main\",\"head\":{\"short_sha\":\"abc1234\",\"subject\":\"init\"},\"worktree\":{\"path\":\"/tmp/a b\",\"current\":true}},{\"branch\":null,\"worktree\":{\"path\":\"/tmp/d\\ne\",\"detached\":true}}]}'"
       (mapcar #'worktrunk-list--entry (worktrunk--worktrees)))
     '((("main" . "/tmp/a b") ["main" "*" "" "abc1234" "/tmp/a b" "init"])
        ((nil . "/tmp/d\ne") ["(detached)" "" "" "" "/tmp/d e" ""])))
    (:equal
     (worktrunk-test--with-wt "echo '[{\"branch\":\"main\",\"path\":\"/tmp/a b\"}]'"
       (worktrunk--branch-names t t))
     '("main"))
    (:equal
     (worktrunk-test--with-wt "echo '{\"schema\":2,\"items\":[]}'"
       (worktrunk--worktrees))
     nil)))

(cort-deftest worktrunk/list-status
  '((:equal
     (worktrunk-test--with-wt
         "echo '{\"schema\":2,\"items\":[{\"branch\":\"clean\",\"worktree\":{\"path\":\"/tmp/clean\",\"changes\":{\"staged\":false,\"modified\":false,\"untracked\":false,\"renamed\":false,\"deleted\":false}}},{\"branch\":null,\"worktree\":{\"path\":\"/tmp/detached\",\"changes\":{\"untracked\":true}}},{\"branch\":\"gone\",\"worktree\":{\"path\":\"/tmp/gone\",\"prunable\":{\"reason\":\"gone\"}}},{\"branch\":\"bare\",\"head\":null,\"worktree\":{\"path\":\"/tmp/bare\",\"changes\":null}},{\"branch\":\"no-tree\"}]}'"
       (mapcar (lambda (item)
                 (aref (cadr (worktrunk-list--entry item)) 2))
               (worktrunk--worktrees)))
     '("Clean" "Dirty" "Prunable" "" "No worktree"))
    (:equal
     (worktrunk-test--with-wt
         "echo '[{\"branch\":\"legacy\",\"path\":\"/tmp/legacy\",\"working_tree\":{\"renamed\":true}},{\"branch\":\"conflict\",\"path\":\"/tmp/conflict\",\"operation_state\":\"conflicts\"}]'"
       (mapcar (lambda (item)
                 (aref (cadr (worktrunk-list--entry item)) 2))
               (worktrunk--worktrees)))
     '("Dirty" "Conflicted"))))

(cort-deftest worktrunk/remote-branch-completion
  '((:equal
     (worktrunk-test--with-wt
         "test \"$*\" = 'list --format=json --branches --remotes' || exit 9
echo '{\"schema\":2,\"items\":[{\"branch\":\"topic\"},{\"branch\":\"topic\"},{\"branch\":\"topic\",\"remote\":\"origin\"},{\"branch\":\"topic\",\"remote\":\"upstream\"},{\"branch\":null},{\"branch\":\"legacy\",\"remote\":{\"name\":\"origin\"}}]}'"
       (worktrunk--branch-names t t))
     '("topic" "origin/topic" "upstream/topic" "legacy"))))

(cort-deftest worktrunk/invalid-list-json
  '((:equal
     (mapcar (lambda (script)
               (worktrunk-test--with-wt script
                 (let ((before (buffer-list)))
                   (condition-case err
                       (worktrunk-list)
                     (user-error
                      (list (string-prefix-p "Invalid Worktrunk"
                                             (error-message-string err))
                            (cl-set-difference (buffer-list) before)))))))
             '("printf ''" "echo '{'" "echo '[] []'" "echo '[null,2]'"
               "echo '[{\"path\":\"relative\"}]'"
               "echo '[{\"path\":\"/ssh:example.invalid:/repo\"}]'"))
     '((t nil) (t nil) (t nil) (t nil) (t nil) (t nil)))
    (:equal
     (worktrunk-test--with-wt "echo '{\"schema\":3,\"items\":[]}'"
       (condition-case err
           (worktrunk--worktrees)
         (user-error (error-message-string err))))
     "Unsupported Worktrunk list JSON format")))

(cort-deftest worktrunk/list-failure
  '((:equal
     (worktrunk-test--with-wt "echo 'not a repository' >&2; exit 9"
       (let ((before (buffer-list)))
         (condition-case err
             (worktrunk-list)
           (user-error
            (list (error-message-string err)
                  (cl-set-difference (buffer-list) before))))))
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
     "Worktrunk list failed (exit 3)")
    (:equal
     (condition-case err
         (worktrunk-switch "")
       (user-error (error-message-string err)))
     "A branch or worktree path is required")
    (:equal
     (condition-case err
         (worktrunk-remove "")
       (user-error (error-message-string err)))
     "A branch or worktree path is required")))

(defun worktrunk-test--wait (process)
  "Wait for PROCESS to exit, failing if the fixture hangs."
  (let ((deadline (+ (float-time) 5)))
    (while (and (process-live-p process) (< (float-time) deadline))
      (accept-process-output process 0.05))
    (when (process-live-p process)
      (error "Worktrunk test process did not finish"))
    (accept-process-output process 0.05)))

(defun worktrunk-test--switch (backend)
  "Exercise the switch callback and argument passing for BACKEND."
  (worktrunk-test--with-wt
      "printf '%s' \"$2\" > branch
printf '%s' \"$WORKTRUNK_DIRECTIVE_CD_FILE\" > directive
printf '%s' \"$PWD/target with spaces\" > \"$WORKTRUNK_DIRECTIVE_CD_FILE\""
    (let* ((worktrunk-terminal-backend backend)
           (branch "feat/a'!$")
           (destination (expand-file-name "target with spaces"))
           (directive-log (expand-file-name "directive"))
           (branch-log (expand-file-name "branch"))
           (origin (current-buffer))
           terminal)
      (make-directory destination)
      (unwind-protect
          (save-window-excursion
            (setq terminal (worktrunk-switch branch))
            (when-let* ((process (get-buffer-process terminal)))
              (worktrunk-test--wait process))
            (let ((dired-buffer (window-buffer (selected-window))))
              (unwind-protect
                  (list (buffer-local-value 'major-mode dired-buffer)
                        (equal (buffer-local-value 'default-directory terminal)
                               (file-name-as-directory destination))
                        (with-temp-buffer
                          (insert-file-contents branch-log)
                          (buffer-string))
                        (with-temp-buffer
                          (insert-file-contents directive-log)
                          (file-exists-p (buffer-string))))
                (unless (memq dired-buffer (list origin terminal))
                  (kill-buffer dired-buffer)))))
        (when (buffer-live-p terminal)
          (kill-buffer terminal))))))

(cort-deftest worktrunk/terminal-switch
  '((:equal (worktrunk-test--switch 'shell) '(dired-mode t "feat/a'!$" nil))
    (:equal (worktrunk-test--switch 'term) '(dired-mode t "feat/a'!$" nil))))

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
     '(t dired-mode t "feat/a'!$" nil))
    (:equal
     (worktrunk-test--switch-during-hook 'shell 'comint-exec-hook)
     '(t dired-mode t "feat/a'!$" nil))
    (:equal
     (worktrunk-test--switch-during-hook 'term 'term-mode-hook)
     '(t dired-mode t "feat/a'!$" nil))))

(cort-deftest worktrunk/list-stale-target
  '((:equal
     (let ((path (make-temp-file "worktrunk-stale " t)))
       (unwind-protect
           (with-temp-buffer
             (worktrunk-list-mode)
             (setq tabulated-list-entries
                   (list (worktrunk-list--entry
                          `((branch . "topic") (path . ,path)))))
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
                               worktrunk-list-copy-path)))))
         (when (file-directory-p path) (delete-directory path))))
     '(t "Worktree moved or removed (press g to refresh)"
         "Worktree moved or removed (press g to refresh)"
         "Worktree moved or removed (press g to refresh)"))))

(cort-deftest worktrunk/terminal-cancel
  '((:equal
     (worktrunk-test--with-wt
         "printf '%s' \"$WORKTRUNK_DIRECTIVE_CD_FILE\" > directive
exec sleep 20"
       (let ((worktrunk-terminal-backend 'shell)
             (log (expand-file-name "directive")))
         (save-window-excursion
           (let* ((terminal (worktrunk-switch "topic"))
                  (process (get-buffer-process terminal)))
             (unwind-protect
                 (progn
                   (let ((deadline (+ (float-time) 5)))
                     (while (and (not (file-exists-p log))
                                 (< (float-time) deadline))
                       (accept-process-output process 0.05)))
                   (set-process-query-on-exit-flag process nil)
                   (kill-buffer terminal)
                   (with-temp-buffer
                     (insert-file-contents log)
                     (list (process-live-p process)
                           (file-exists-p (buffer-string)))))
               (when (buffer-live-p terminal)
                 (set-process-query-on-exit-flag process nil)
                 (kill-buffer terminal)))))))
     '(nil nil))))

(defun worktrunk-test--git (&rest args)
  "Run fixture setup ARGS through Git without system or user configuration."
  (with-temp-buffer
    (unless (eq 0 (apply #'process-file "git" nil t nil
                         "-c" "core.hooksPath=/dev/null"
                         "-c" "user.name=Fixture"
                         "-c" "user.email=fixture@example.invalid"
                         "-c" "commit.gpgsign=false" args))
      (error "Could not set up Git fixture: %s" (buffer-string)))))

(defun worktrunk-test--list-workflow ()
  "Use list, copy, switch and refresh from a disposable repository."
  (worktrunk-test--with-wt
      "git rev-parse --is-inside-work-tree >/dev/null || exit 9
case \"$1\" in
  list) cat \"$WORKTRUNK_TEST_ROOT/list.json\" ;;
  switch)
    printf '%s\\n%s' \"$PWD\" \"$2\" > \"$WORKTRUNK_TEST_ROOT/switch-log\"
    printf '%s' \"$2\" > \"$WORKTRUNK_DIRECTIVE_CD_FILE\" ;;
  *) exit 10 ;;
esac"
    (let* ((process-environment (copy-sequence process-environment))
           (root default-directory)
           (origin (expand-file-name "former worktree" root))
           (destination (expand-file-name "detached 'with spaces " root))
           (worktrunk-terminal-backend 'shell)
           (kill-ring nil)
           (kill-ring-yank-pointer nil)
           (interprogram-cut-function nil)
           (before (buffer-list))
           list-buffer terminal)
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
      (with-temp-file (expand-file-name "list.json" root)
        (insert (json-encode
                 (list (cons 'schema 2)
                       (cons 'items (vector (list (cons 'worktree
                                                       (list (cons 'path destination)))
                                                 (cons 'branch nil))))))))
      (unwind-protect
          (save-window-excursion
            (let ((default-directory (file-name-as-directory origin)))
              (worktrunk-list)
              (setq list-buffer (current-buffer)))
            (with-current-buffer list-buffer
              (goto-char (point-min))
              (call-interactively (key-binding (kbd "w")))
              (delete-directory origin t)
              (setq terminal (worktrunk-list-switch)))
            (when-let* ((process (get-buffer-process terminal)))
              (worktrunk-test--wait process))
            (let ((mode (buffer-local-value
                         'major-mode (window-buffer (selected-window)))))
              (with-current-buffer list-buffer
                (worktrunk-list-refresh)
                (list (equal (car kill-ring) destination)
                      mode
                      (equal default-directory (file-name-as-directory destination))
                      (with-temp-buffer
                        (insert-file-contents (expand-file-name "switch-log" root))
                        (equal (buffer-string)
                               (concat destination "\n" destination)))))))
        (dolist (buffer (cl-set-difference (buffer-list) before))
          (when (or (memq buffer (list list-buffer terminal))
                    (eq (buffer-local-value 'major-mode buffer) 'dired-mode))
            (kill-buffer buffer)))))))

(cort-deftest worktrunk/list-workflow
  '((:equal (worktrunk-test--list-workflow) '(t dired-mode t t))))

;;; worktrunk-tests.el ends here
