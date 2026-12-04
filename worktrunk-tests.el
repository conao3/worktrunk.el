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
     '(("master" . "/tmp/foo") ["master" "*" "abc1234" "/tmp/foo" "init"]))
    (:equal
     (worktrunk-list--entry
      '((branch . "feature")
        (path . "/tmp/feature")
        (commit (short_sha . "deadbee") (message . "wip"))
        (is_current . :json-false)))
     '(("feature" . "/tmp/feature") ["feature" "" "deadbee" "/tmp/feature" "wip"]))
    (:equal
     (worktrunk-list--entry
      '((branch)
        (path)
        (commit)
        (is_current . :json-false)))
     '((nil) ["(detached)" "" "" "" ""]))))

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
     '((("main" . "/tmp/a b") ["main" "*" "abc1234" "/tmp/a b" "init"])
        ((nil . "/tmp/d\ne") ["(detached)" "" "" "/tmp/d e" ""])))
    (:equal
     (worktrunk-test--with-wt "echo '[{\"branch\":\"main\",\"path\":\"/tmp/a b\"}]'"
       (worktrunk--branch-names t t))
     '("main"))
    (:equal
     (worktrunk-test--with-wt "echo '{\"schema\":2,\"items\":[]}'"
       (worktrunk--worktrees))
     nil)))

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
               (list (equal target path)
                     (condition-case err
                         (worktrunk-list--current-target)
                       (user-error (error-message-string err))))))
         (when (file-directory-p path) (delete-directory path))))
     '(t "Worktree moved or removed (press g to refresh)"))))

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

;; (provide 'worktrunk-tests)

;;; worktrunk-tests.el ends here
