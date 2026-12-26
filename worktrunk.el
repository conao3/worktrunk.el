;;; worktrunk.el --- Worktrunk integration  -*- lexical-binding: t; -*-

;; Copyright (C) 2024-2026  Naoya Yamashita

;; Author: Naoya Yamashita <conao3@gmail.com>
;; Version: 0.0.1
;; Keywords: convenience
;; Package-Requires: ((emacs "31.1"))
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

;; Worktrunk integration.

;; This package wraps the `wt' command-line tool from worktrunk
;; (https://github.com/max-sixty/worktrunk), version 0.84.0 or later.
;; Interactive subcommands run inside an Emacs terminal buffer; the
;; backend is selectable via `worktrunk-terminal-backend' and defaults
;; to `shell-mode'.


;;; Code:

(require 'comint)
(require 'diff-mode)
(require 'dired)
(require 'hl-line)
(require 'seq)
(require 'subr-x)
(require 'tabulated-list)

(declare-function shell-mode "shell" ())
(declare-function term-mode "term" ())
(declare-function term-char-mode "term" ())
(declare-function term-exec "term" (buffer name command startfile switches))
(declare-function vterm-mode "vterm" ())
(declare-function eat-mode "eat" ())
(declare-function eat-exec "eat" (buffer name command startfile switches))

(defvar vterm-shell)
(defvar vterm-kill-buffer-on-exit)
(defvar eat-kill-buffer-on-exit)

(defgroup worktrunk nil
  "Worktrunk integration."
  :group 'convenience
  :prefix "worktrunk-"
  :link '(url-link :tag "GitHub" "https://github.com/conao3/worktrunk.el"))

(defface worktrunk-status-clean
  '((t :inherit success))
  "Face for clean worktrees in `worktrunk-list-mode'."
  :group 'worktrunk)

(defface worktrunk-status-dirty
  '((t :inherit warning))
  "Face for dirty worktrees in `worktrunk-list-mode'."
  :group 'worktrunk)

(defface worktrunk-status-conflicted
  '((t :inherit error))
  "Face for conflicted worktrees in `worktrunk-list-mode'."
  :group 'worktrunk)

(defface worktrunk-status-operation
  '((t :inherit warning))
  "Face for worktrees with a Git operation in progress in `worktrunk-list-mode'."
  :group 'worktrunk)

(defface worktrunk-status-locked
  '((t :inherit font-lock-constant-face))
  "Face for locked worktrees in `worktrunk-list-mode'."
  :group 'worktrunk)

(defface worktrunk-status-prunable
  '((t :inherit shadow))
  "Face for prunable or missing worktrees in `worktrunk-list-mode'."
  :group 'worktrunk)

(defface worktrunk-current
  '((t :inherit bold))
  "Face for the current worktree marker in `worktrunk-list-mode'."
  :group 'worktrunk)

(defcustom worktrunk-executable "wt"
  "Path to the wt executable."
  :group 'worktrunk
  :type 'string)

(defcustom worktrunk-terminal-backend 'shell
  "Terminal backend used to run interactive wt subcommands.

Each command runs in a fresh buffer and leaves its output there.  Backends
that depend on third-party packages (`vterm', `eat') are loaded
on demand and signal an error when unavailable."
  :group 'worktrunk
  :type '(choice (const :tag "shell-mode" shell)
                 (const :tag "term-mode" term)
                 (const :tag "vterm-mode" vterm)
                 (const :tag "eat-mode" eat)))

(defcustom worktrunk-buffer-name-function
  #'worktrunk-default-buffer-name
  "Function returning the terminal buffer name for a subcommand.
Called with one string argument: the wt subcommand."
  :group 'worktrunk
  :type 'function)

(defcustom worktrunk-after-switch-function #'dired
  "Function called with the worktree directory after a successful switch.
It runs only while the terminal buffer is still shown in the selected,
non-dedicated window.  Otherwise, or when the value is nil, Worktrunk
updates the terminal buffer's `default-directory' and reports the
destination in the echo area."
  :group 'worktrunk
  :type '(choice (function-item :tag "Open in Dired" dired)
                 (function-item :tag "Switch project" project-switch-project)
                 (const :tag "Do nothing" nil)
                 (function :tag "Other function")))

(defun worktrunk-default-buffer-name (subcommand)
  "Return the default terminal buffer name for SUBCOMMAND."
  (format "*worktrunk %s*" subcommand))

(defun worktrunk--executable ()
  "Find the configured executable or report an actionable error."
  (or (when (and (stringp worktrunk-executable)
                 (not (string-empty-p worktrunk-executable))
                 (not (string-match-p "\0" worktrunk-executable)))
        (let ((candidate (if (file-name-directory worktrunk-executable)
                             (and (worktrunk--local-absolute-path-p worktrunk-executable)
                                  (let ((file-name-handler-alist nil))
                                    (and (file-executable-p worktrunk-executable)
                                         (not (file-directory-p worktrunk-executable))))
                                  worktrunk-executable)
                           (let ((exec-path (seq-filter #'worktrunk--local-absolute-path-p
                                                        exec-path)))
                             (executable-find worktrunk-executable)))))
          (and (worktrunk--local-absolute-path-p candidate) candidate)))
      (user-error "Worktrunk executable not found: %s (see https://worktrunk.dev to install wt)"
                  worktrunk-executable)))

(defun worktrunk--file-name-quoted-p (name)
  "Return non-nil when NAME is quoted with prefix \"/:\"."
  (let ((file-name-handler-alist nil))
    (string-prefix-p "/:" (file-local-name name))))

(defun worktrunk--local-absolute-path-p (path)
  "Return non-nil when PATH is an absolute local file name."
  (and (stringp path)
       (not (string-match-p "\0" path))
       (not (string-prefix-p "~" path))
       (not (worktrunk--file-name-quoted-p path))
       (file-name-absolute-p path)
       (not (file-remote-p path))))

(defun worktrunk--current-directory ()
  "Return the expanded, normalized local working directory."
  (unless (and (stringp default-directory)
               (not (string-match-p "\0" default-directory))
               (not (worktrunk--file-name-quoted-p default-directory))
               (not (file-remote-p default-directory)))
    (user-error "Worktrunk requires a local working directory"))
  (let ((directory (file-name-as-directory
                    (condition-case nil
                        (expand-file-name default-directory)
                      (error
                       (user-error "Worktrunk requires a local working directory"))))))
    (unless (worktrunk--local-absolute-path-p directory)
      (user-error "Worktrunk requires a local working directory"))
    (let ((file-name-handler-alist nil))
      (unless (file-directory-p directory)
        (user-error "Worktrunk working directory no longer exists")))
    directory))

(defun worktrunk--check-arg (value &optional empty-message)
  "Require VALUE to be a nonempty string without NUL bytes.
Signal `user-error' with EMPTY-MESSAGE when invalid."
  (unless (and (stringp value)
               (not (string-empty-p value))
               (not (string-match-p "\0" value)))
    (user-error "%s" (or empty-message "A branch or worktree path is required"))))

(defun worktrunk--call (&rest args)
  "Run wt synchronously with ARGS and return its standard output."
  (let ((default-directory (worktrunk--current-directory))
        (program (worktrunk--executable))
        (process-environment (copy-sequence process-environment))
        (coding-system-for-read 'utf-8-unix)
        (coding-system-for-write 'utf-8-unix)
        (stderr (let ((file-name-handler-alist nil))
                  (make-temp-file "worktrunk-stderr-"))))
    (setenv "WORKTRUNK_DIRECTIVE_CD_FILE" nil)
    (setenv "WORKTRUNK_DIRECTIVE_EXEC_FILE" nil)
    (setenv "CLICOLOR_FORCE" nil)
    (setenv "NO_COLOR" "1")
    (unwind-protect
        (with-temp-buffer
          (let ((status (condition-case err
                            (apply #'call-process program nil
                                   (list (current-buffer) stderr) nil args)
                          (file-error
                           (user-error "Could not run Worktrunk %s: %s"
                                       (car args) (error-message-string err))))))
            (unless (eq status 0)
              (let* ((out (string-trim (buffer-string)))
                     (err (let ((file-name-handler-alist nil))
                            (with-temp-buffer
                              (insert-file-contents stderr)
                              (string-trim (buffer-string)))))
                     (diagnostic (string-join
                                  (seq-remove #'string-empty-p (list out err))
                                  "\n")))
                (user-error "Worktrunk %s failed (%s)%s" (car args)
                            (if (integerp status) (format "exit %s" status) status)
                            (if (string-empty-p diagnostic) ""
                              (concat ": " diagnostic)))))
            (buffer-string)))
      (let ((file-name-handler-alist nil))
        (ignore-errors (delete-file stderr))))))

(defun worktrunk--call-json (&rest args)
  "Run wt with ARGS and parse a single JSON value from its output."
  (let ((output (apply #'worktrunk--call args)))
    (condition-case err
        (json-parse-string output
                           :object-type 'alist
                           :null-object nil
                           :false-object :json-false)
      (json-error
       (user-error "Invalid Worktrunk JSON: %s" (error-message-string err))))))

(defun worktrunk--shell-command (program args)
  "Quote PROGRAM and ARGS for the POSIX shell used by Vterm."
  (mapconcat (lambda (arg)
               (concat "'" (replace-regexp-in-string "'" "'\\''" arg t t) "'"))
             (cons program args) " "))

(defvar worktrunk--active-directives nil
  "Active temporary directive files awaiting cleanup.")

(defvar-local worktrunk--directive-file nil
  "Temporary directive file associated with the current terminal buffer.")

(defvar-local worktrunk--last-process nil
  "Process started for the current terminal buffer.")

(defun worktrunk--cleanup-directive (directive)
  "Delete temporary DIRECTIVE file and untrack it."
  (when directive
    (setq worktrunk--active-directives
          (delete directive worktrunk--active-directives))
    (let ((file-name-handler-alist nil))
      (ignore-errors (delete-file directive)))))

(defun worktrunk--cleanup-all-directives ()
  "Delete all remaining temporary directive files."
  (dolist (directive (copy-sequence worktrunk--active-directives))
    (worktrunk--cleanup-directive directive)))

(add-hook 'kill-emacs-hook #'worktrunk--cleanup-all-directives)

(defun worktrunk--resolve-directive-path (raw)
  "Return a valid local directory from RAW directive contents, or nil."
  (when (and (stringp raw) (not (string-empty-p raw)))
    (let ((trimmed (if (string-match "\r?\n\\'" raw)
                       (substring raw 0 (match-beginning 0))
                     raw))
          (file-name-handler-alist nil))
      (cond
       ((and (worktrunk--local-absolute-path-p raw)
             (file-directory-p raw))
        raw)
       ((and (not (equal trimmed raw))
             (worktrunk--local-absolute-path-p trimmed)
             (file-directory-p trimmed))
        trimmed)))))

(defvar worktrunk--origin-list-buffer nil
  "List buffer that initiated the current terminal command, if any.")

(defvar worktrunk--pending-removed-path nil
  "Worktree directory path expected to be removed by the current command.")

(defconst worktrunk--removal-poll-interval 0.25
  "Seconds between checks for a worktree that wt removes in the background.")

(defconst worktrunk--removal-timeout 30
  "Seconds to wait for a worktree that wt removes in the background.")

(defun worktrunk--visited-path (buffer)
  "Return the expanded local file or Dired path visited by BUFFER, or nil."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (let ((target (or buffer-file-name
                        (and (derived-mode-p 'dired-mode)
                             (or (and (stringp dired-directory) dired-directory)
                                 default-directory)))))
        (when (and (stringp target)
                   (not (string-match-p "\0" target))
                   (not (worktrunk--file-name-quoted-p target))
                   (not (file-remote-p target)))
          (let ((expanded (ignore-errors (expand-file-name target))))
            (and (worktrunk--local-absolute-path-p expanded) expanded)))))))

(defun worktrunk--visiting-buffers ()
  "Return a list of (BUFFER PATH TRUENAME) for buffers visiting local paths."
  (seq-keep (lambda (buffer)
              (when-let* ((path (worktrunk--visited-path buffer))
                          (truename (let ((file-name-handler-alist nil))
                                      (or (ignore-errors (file-truename path)) path))))
                (list buffer path truename)))
            (buffer-list)))

(defun worktrunk--buffers-in-directory (directory &optional visiting)
  "Return live file or Dired buffers visiting paths under DIRECTORY.
VISITING is the result of `worktrunk--visiting-buffers', which callers
checking several directories compute once."
  (when (worktrunk--local-absolute-path-p directory)
    (let* ((visiting (or visiting (worktrunk--visiting-buffers)))
           (file-name-handler-alist nil)
           (dir (file-name-as-directory directory))
           ;; Symbolic links are followed only while DIRECTORY exists.
           (true-dir (and (file-directory-p dir)
                          (file-name-as-directory (file-truename dir)))))
      (seq-keep (pcase-lambda (`(,buffer ,path ,truename))
                  (and (or (string-prefix-p dir (file-name-as-directory path))
                           (and true-dir
                                (string-prefix-p
                                 true-dir (file-name-as-directory truename))))
                       buffer))
                visiting))))

(defun worktrunk--removed-buffers (directory recorded)
  "Return buffers to close for the removed worktree DIRECTORY.
RECORDED is an alist from buffer to the path it visited under DIRECTORY
before the removal."
  (seq-union (seq-keep (pcase-lambda (`(,buffer . ,path))
                         (and (equal path (worktrunk--visited-path buffer))
                              buffer))
                       recorded)
             (worktrunk--buffers-in-directory directory)
             #'eq))

(defun worktrunk--prompt-close-removed-buffers (directory recorded deadline)
  "Prompt to kill buffers visiting removed worktree DIRECTORY.
RECORDED is as in `worktrunk--removed-buffers'.  While DIRECTORY still
exists or the minibuffer is busy, check again later until the time
DEADLINE.  Never prompt when DIRECTORY survives."
  (when (worktrunk--local-absolute-path-p directory)
    (let ((exists (let ((file-name-handler-alist nil))
                    (file-directory-p directory))))
      (if (and (or exists (active-minibuffer-window))
               (< (float-time) deadline))
          (run-at-time worktrunk--removal-poll-interval nil
                       #'worktrunk--prompt-close-removed-buffers
                       directory recorded deadline)
        (when-let* ((buffers (and (not exists)
                                  (worktrunk--removed-buffers directory recorded))))
          (when (yes-or-no-p
                 (format "Close %d buffer%s visiting removed worktree %s? "
                         (length buffers)
                         (if (= (length buffers) 1) "" "s")
                         directory))
            (dolist (buf buffers)
              (when (buffer-live-p buf)
                (kill-buffer buf)))))))))

(defun worktrunk--schedule-post-finish (list-buffer removed-path recorded)
  "Refresh LIST-BUFFER and offer closing buffers for REMOVED-PATH.
RECORDED is as in `worktrunk--removed-buffers'."
  (when (buffer-live-p list-buffer)
    (condition-case err
        (with-current-buffer list-buffer
          (worktrunk-list-refresh))
      (error
       (message "Could not refresh Worktrunk list: %s"
                (error-message-string err)))))
  (when removed-path
    (run-at-time 0 nil #'worktrunk--prompt-close-removed-buffers
                 removed-path recorded
                 (+ (float-time) worktrunk--removal-timeout))))

(defun worktrunk--resolve-removed-path (target)
  "Resolve local worktree path for TARGET before removal, if known."
  (cond
   ((and (worktrunk--local-absolute-path-p target)
         (let ((file-name-handler-alist nil))
           (file-directory-p target)))
    (file-name-as-directory target))
   ((stringp target)
    (condition-case nil
        (seq-some (lambda (item)
                    (when (equal (worktrunk--text-field 'branch item) target)
                      (when-let* ((path (worktrunk--item-path item)))
                        (file-name-as-directory path))))
                  (worktrunk--worktrees nil nil t))
      (error nil)))))

(defun worktrunk--run-in-terminal (subcommand &rest args)
  "Run wt SUBCOMMAND with ARGS through `worktrunk-terminal-backend'."
  (let* ((directory (worktrunk--current-directory))
         (default-directory directory)
         (origin-list (and (buffer-live-p worktrunk--origin-list-buffer)
                           worktrunk--origin-list-buffer))
         (removed-path worktrunk--pending-removed-path)
         (recorded (when removed-path
                     (mapcar (lambda (buf) (cons buf (worktrunk--visited-path buf)))
                             (worktrunk--buffers-in-directory removed-path))))
         (handler (alist-get worktrunk-terminal-backend
                             '((shell . worktrunk--run-shell)
                               (term . worktrunk--run-term)
                               (vterm . worktrunk--run-vterm)
                               (eat . worktrunk--run-eat))))
         (program (worktrunk--executable))
         (buffer (generate-new-buffer
                  (funcall worktrunk-buffer-name-function subcommand)))
         (process-environment (copy-sequence process-environment))
         directive started)
    (unwind-protect
        (progn
          (unless handler
            (user-error "Unknown `worktrunk-terminal-backend': %S"
                        worktrunk-terminal-backend))
          (when (member subcommand '("switch" "remove" "merge"))
            (setq directive (let ((file-name-handler-alist nil))
                              (make-temp-file "worktrunk-cd-")))
            (push directive worktrunk--active-directives))
          (setenv "WORKTRUNK_DIRECTIVE_CD_FILE" directive)
          (setenv "WORKTRUNK_DIRECTIVE_EXEC_FILE" nil)
          (with-current-buffer buffer
            (setq default-directory directory))
          (pop-to-buffer buffer)
          (with-current-buffer buffer
            (delay-mode-hooks
              (funcall handler buffer program (cons subcommand args))))
          (let* ((process (or (get-buffer-process buffer)
                              (buffer-local-value 'worktrunk--last-process buffer)
                              (user-error "Worktrunk %s failed to start" subcommand)))
                 (sentinel (process-sentinel process))
                 (finish (lambda (proc event)
                           (when (and (memq (process-status proc) '(exit signal))
                                      (not (process-get proc 'worktrunk-finished)))
                             (process-put proc 'worktrunk-finished t)
                             (worktrunk--terminal-finished
                              proc event sentinel subcommand directive)))))
            (process-put process 'worktrunk-origin-list origin-list)
            (process-put process 'worktrunk-removed-path removed-path)
            (process-put process 'worktrunk-removed-buffers recorded)
            (with-current-buffer buffer
              (setq-local worktrunk--directive-file directive)
              (add-hook 'kill-buffer-hook #'worktrunk--cancel-terminal nil t))
            (set-process-sentinel process finish)
            (when (memq (process-status process) '(exit signal))
              (funcall finish process "finished\n"))
            (when (buffer-live-p buffer)
              (with-current-buffer buffer
                (run-mode-hooks)))
            (setq started t))
          buffer)
      (unless started
        (when (buffer-live-p buffer)
          (when-let* ((proc (get-buffer-process buffer)))
            (set-process-query-on-exit-flag proc nil))
          (let ((kill-buffer-query-functions nil))
            (kill-buffer buffer)))
        (worktrunk--cleanup-directive directive)))))

(defun worktrunk--cancel-terminal ()
  "Stop the Worktrunk process when its terminal buffer is killed."
  (let ((process (get-buffer-process (current-buffer)))
        (directive worktrunk--directive-file))
    (setq-local worktrunk--directive-file nil)
    (when process
      (process-put process 'worktrunk-cancelled t)
      (ignore-errors (delete-process process)))
    (worktrunk--cleanup-directive directive)))

(defun worktrunk--after-switch (buffer destination)
  "Follow the switch run in terminal BUFFER to the DESTINATION directory.
Call `worktrunk-after-switch-function' only when BUFFER is still shown in
the selected, non-dedicated window; otherwise just report DESTINATION."
  (if (and worktrunk-after-switch-function
           (eq (window-buffer (selected-window)) buffer)
           (not (window-dedicated-p (selected-window))))
      (condition-case err
          (save-current-buffer
            ;; Process sentinels inhibit quitting, but the function may prompt.
            (with-local-quit
              (funcall worktrunk-after-switch-function destination)))
        (error
         (message "Could not open Worktrunk directory %s: %s"
                  destination (error-message-string err))))
    (message "Worktrunk switched to %s" destination)))

(defun worktrunk--terminal-finished (process event sentinel subcommand directive)
  "Handle PROCESS exit EVENT, its SENTINEL and the SUBCOMMAND's cd DIRECTIVE."
  (let ((status (process-exit-status process))
        (buffer (process-buffer process))
        (success (and (eq (process-status process) 'exit)
                      (zerop (process-exit-status process))))
        (cancelled (process-get process 'worktrunk-cancelled))
        raw destination read-failed)
    (set-process-sentinel process sentinel)
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (setq-local worktrunk--directive-file nil)))
    (when directive
      (unwind-protect
          (when (and success (not cancelled) (buffer-live-p buffer))
            (condition-case err
                (let ((coding-system-for-read 'utf-8-unix)
                      (file-name-handler-alist nil))
                  (with-temp-buffer
                    (insert-file-contents directive)
                    (setq raw (buffer-string))))
              (file-error
               (setq read-failed t)
               (message "Could not read Worktrunk directory change: %s"
                        (error-message-string err)))))
        (worktrunk--cleanup-directive directive)))
    (when sentinel
      (let ((vterm-kill-buffer-on-exit nil)
            (eat-kill-buffer-on-exit nil))
        (funcall sentinel process event)))
    (when (and (not cancelled) (buffer-live-p buffer))
      (cond
       ((not success)
        (message "Worktrunk %s failed (status %s). See %s"
                 subcommand status (buffer-name buffer)))
       (t
        (when (and (not read-failed) (stringp raw) (not (string-empty-p raw)))
          (setq destination (worktrunk--resolve-directive-path raw))
          (if (not destination)
              (message "Ignoring invalid Worktrunk directory change: %s"
                       (string-trim-right raw "[\r\n]+"))
            (with-current-buffer buffer
              (setq default-directory (file-name-as-directory destination)))
            (when (equal subcommand "switch")
              (worktrunk--after-switch buffer destination))))
        (worktrunk--schedule-post-finish
         (process-get process 'worktrunk-origin-list)
         (process-get process 'worktrunk-removed-path)
         (process-get process 'worktrunk-removed-buffers)))))))

(defun worktrunk--run-shell (buffer program args)
  "Run PROGRAM with ARGS in the `shell-mode' BUFFER."
  (require 'shell)
  (let ((process-connection-type t))
    (let (comint-exec-hook)
      (apply #'make-comint-in-buffer "worktrunk" buffer program nil args))
    (let ((proc (get-buffer-process buffer)))
      (with-current-buffer buffer
        (shell-mode)
        (setq-local worktrunk--last-process proc)
        (run-mode-hooks 'comint-exec-hook)))))

(defun worktrunk--run-term (buffer program args)
  "Run PROGRAM with ARGS in the `term-mode' BUFFER."
  (require 'term)
  (with-current-buffer buffer
    (term-mode)
    (term-exec buffer "worktrunk" program nil args)
    (setq-local worktrunk--last-process (get-buffer-process buffer))
    (term-char-mode)))

(defun worktrunk--run-vterm (buffer program args)
  "Run PROGRAM with ARGS in the Vterm BUFFER."
  (unless (require 'vterm nil t)
    (user-error "Package `vterm' is not available"))
  (with-current-buffer buffer
    (let ((vterm-shell (worktrunk--shell-command program args))
          (vterm-kill-buffer-on-exit nil))
      (vterm-mode))
    (setq-local vterm-kill-buffer-on-exit nil)
    (setq-local worktrunk--last-process (get-buffer-process buffer))))

(defun worktrunk--run-eat (buffer program args)
  "Run PROGRAM with ARGS in the Eat BUFFER."
  (unless (require 'eat nil t)
    (user-error "Package `eat' is not available"))
  (with-current-buffer buffer
    (let ((eat-kill-buffer-on-exit nil))
      (eat-mode))
    (setq-local eat-kill-buffer-on-exit nil)
    (let ((eat-kill-buffer-on-exit nil))
      (eat-exec buffer "worktrunk" program nil args))
    (setq-local worktrunk--last-process (get-buffer-process buffer))))

(defconst worktrunk--list-environment
  '("WORKTRUNK_LIST__JSON_SCHEMA=2"
    "WORKTRUNK_LIST__FULL=false"
    "WORKTRUNK_LIST__BRANCHES=false"
    "WORKTRUNK_LIST__REMOTES=false")
  "Environment isolating wt list from the user's [list] configuration.
Command-line flags still take precedence over these values.")

(defun worktrunk--worktrees (&optional with-branches with-remotes minimal)
  "Return parsed wt JSON list items.
With WITH-BRANCHES, include branches without worktrees.  With
WITH-REMOTES, include remote-only branches.  With MINIMAL, skip the
costly working tree status and divergence facts."
  (let* ((process-environment
          (append worktrunk--list-environment process-environment))
         (data (apply #'worktrunk--call-json "list" "--format=json"
                      (append (when minimal '("--minimal"))
                              (when with-branches '("--branches"))
                              (when with-remotes '("--remotes")))))
         (items (worktrunk--field 'items data)))
    (unless (and (equal (worktrunk--field 'schema data) 2) (vectorp items))
      (user-error "Unsupported Worktrunk list JSON format (wt 0.84.0 or later is required)"))
    (mapcar (lambda (item)
              (unless (worktrunk--object-p item)
                (user-error "Invalid Worktrunk list JSON: expected worktree objects"))
              (worktrunk--item-path item)
              item)
            items)))

(defun worktrunk--object-p (value)
  "Return non-nil when VALUE is a nonempty JSON object."
  (and (consp value) (seq-every-p #'consp value)))

(defun worktrunk--field (key object)
  "Get KEY when OBJECT is a JSON object, or return nil."
  (and (worktrunk--object-p object) (alist-get key object)))

(defun worktrunk--text-field (key object)
  "Get the nonempty string at KEY in OBJECT, or return nil."
  (let ((value (worktrunk--field key object)))
    (and (stringp value) (not (string-empty-p value)) value)))

(defun worktrunk--item-path (item)
  "Return the usable local path recorded for ITEM, if any."
  (let ((path (worktrunk--field 'path (worktrunk--field 'worktree item))))
    (when (and path (not (worktrunk--local-absolute-path-p path)))
      (user-error "Invalid Worktrunk list JSON: expected an absolute local path"))
    path))

(defun worktrunk--item-candidate-name (item)
  "Return the completion candidate name for ITEM, or nil."
  (let ((branch (worktrunk--text-field 'branch item))
        (remote (worktrunk--text-field 'remote item)))
    (when branch
      (if remote (concat remote "/" branch) branch))))

(defun worktrunk--branch-candidates (&optional with-branches with-remotes)
  "Return alist of (NAME . ANNOTATION) reported by a minimal wt list.
WITH-BRANCHES and WITH-REMOTES are forwarded to `worktrunk--worktrees'."
  (let (candidates seen)
    (dolist (entry (worktrunk--worktrees with-branches with-remotes t))
      (when-let* ((name (worktrunk--item-candidate-name entry)))
        (unless (member name seen)
          (push name seen)
          (let* ((path (worktrunk--item-path entry))
                 (status (worktrunk-list--status entry path))
                 (parts (delq nil (list (and (not (string-empty-p status)) status)
                                        path)))
                 (annotation (if parts
                                 (concat "  " (string-join parts "  "))
                               "")))
            (push (cons name annotation) candidates)))))
    (nreverse candidates)))

(defun worktrunk--read-branch (prompt &optional with-branches with-remotes default)
  "Read a branch name with completion using PROMPT.
WITH-BRANCHES and WITH-REMOTES toggle additional listings.  DEFAULT
is returned when the input is empty."
  (let* ((candidates (worktrunk--branch-candidates with-branches with-remotes))
         (names (mapcar #'car candidates))
         (completion-extra-properties
          (list :annotation-function
                (lambda (candidate)
                  (or (cdr (assoc candidate candidates)) "")))))
    (completing-read prompt names nil nil nil nil default)))

;;;###autoload
(defun worktrunk-switch (branch &optional create base)
  "Switch to BRANCH worktree, creating it when CREATE is non-nil.
BASE selects the base branch when creating; nil means use the
default branch."
  (interactive
   (let* ((create (and current-prefix-arg t))
          (branch (if create
                      (read-string "New branch: ")
                    (worktrunk--read-branch "Switch to branch: " t t)))
          (base (when create
                  (let ((b (worktrunk--read-branch
                            "Base branch (empty for default): " nil nil "")))
                    (and (not (string-empty-p b)) b)))))
     (list branch create base)))
  (worktrunk--check-arg branch)
  ;; `wt switch [OPTIONS] [BRANCH] [-- <EXECUTE_ARGS>...]' treats arguments
  ;; after `--' as `--execute' arguments, so reject a leading `-' directly
  ;; (except the `-' previous-worktree shortcut when not creating) instead
  ;; of inserting `--' before BRANCH.
  (when (and (string-prefix-p "-" branch)
             (or create (not (equal branch "-"))))
    (user-error "Invalid branch or worktree path: %s" branch))
  (when base
    (worktrunk--check-arg base "Base branch must be a nonempty string"))
  (let ((args (list branch)))
    (when base (setq args (cons (format "--base=%s" base) args)))
    (when create (setq args (cons "--create" args)))
    (apply #'worktrunk--run-in-terminal "switch" args)))

;;;###autoload
(defun worktrunk-create (branch &optional base)
  "Create new BRANCH and worktree.  Optional BASE picks a base branch."
  (interactive
   (list (read-string "New branch: ")
         (let ((b (worktrunk--read-branch
                   "Base branch (empty for default): " nil nil "")))
           (and (not (string-empty-p b)) b))))
  (worktrunk-switch branch t base))

(defun worktrunk--confirm-remove (target force)
  "Ask whether to remove the worktree for TARGET, by force when FORCE."
  (yes-or-no-p (format "%s worktree for `%s'? "
                       (if force "Force remove" "Remove")
                       target)))

;;;###autoload
(defun worktrunk-remove (branch &optional force)
  "Remove the worktree for BRANCH.
With prefix arg or non-nil FORCE, pass --force.  Interactively, a forced
removal asks for confirmation first."
  (interactive
   (let ((branch (worktrunk--read-branch "Remove branch: "))
         (force current-prefix-arg))
     (worktrunk--check-arg branch)
     (when (and force (not (worktrunk--confirm-remove branch force)))
       (user-error "Removal canceled"))
     (list branch force)))
  (worktrunk--check-arg branch)
  (let ((worktrunk--pending-removed-path
         (or worktrunk--pending-removed-path
             (worktrunk--resolve-removed-path branch)))
        (args (list "--foreground" "--" branch)))
    (when force (setq args (cons "--force" args)))
    (apply #'worktrunk--run-in-terminal "remove" args)))

(defun worktrunk--current-root ()
  "Return the root of the worktree containing the current directory.
Fall back to the current directory when Git cannot determine it."
  (let* ((directory (worktrunk--current-directory))
         (default-directory directory)
         (coding-system-for-read 'utf-8-unix)
         (root (with-temp-buffer
                 (and (executable-find "git")
                      (eq 0 (call-process "git" nil '(t nil) nil
                                          "rev-parse" "--show-toplevel"))
                      (string-remove-suffix "\n" (buffer-string))))))
    (if (and (worktrunk--local-absolute-path-p root)
             (let ((file-name-handler-alist nil)) (file-directory-p root)))
        (file-name-as-directory root)
      directory)))

;;;###autoload
(defun worktrunk-merge (&optional target)
  "Merge the current branch into TARGET.
TARGET defaults to the repository's default branch."
  (interactive
   (list (let ((b (worktrunk--read-branch
                   "Merge into (empty for default): " nil nil "")))
           (and (not (string-empty-p b)) b))))
  (when target
    (worktrunk--check-arg target "Target branch must be a nonempty string"))
  (let ((worktrunk--pending-removed-path
         (or worktrunk--pending-removed-path
             (worktrunk--current-root))))
    (apply #'worktrunk--run-in-terminal
           "merge"
           (when target (list "--" target)))))

;;;###autoload
(defun worktrunk-step-commit ()
  "Run wt step commit in a terminal buffer."
  (interactive)
  (worktrunk--run-in-terminal "step" "commit"))

;;;###autoload
(defun worktrunk-step-squash ()
  "Run wt step squash in a terminal buffer."
  (interactive)
  (worktrunk--run-in-terminal "step" "squash"))

;;;###autoload
(defun worktrunk-step-rebase ()
  "Run wt step rebase in a terminal buffer."
  (interactive)
  (worktrunk--run-in-terminal "step" "rebase"))

;;;###autoload
(defun worktrunk-step-push ()
  "Run wt step push in a terminal buffer."
  (interactive)
  (worktrunk--run-in-terminal "step" "push"))

;;;###autoload
(defun worktrunk-step-diff ()
  "Display wt step diff output in a read-only `diff-mode' buffer."
  (interactive)
  (let* ((directory (worktrunk--current-directory))
         (default-directory directory)
         (output (worktrunk--call "step" "diff")))
    (if (string-empty-p (string-trim output))
        (progn
          (message "No Worktrunk diff changes")
          nil)
      (let ((buffer (get-buffer-create "*worktrunk diff*")))
        (with-current-buffer buffer
          (let ((inhibit-read-only t))
            (erase-buffer)
            (setq default-directory directory)
            (insert output)
            (goto-char (point-min))
            (diff-mode)
            (setq buffer-read-only t)))
        (pop-to-buffer buffer)))))

(defvar worktrunk-list-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'worktrunk-list-find-file)
    (define-key map (kbd "s") #'worktrunk-list-switch)
    (define-key map (kbd "c") #'worktrunk-list-create)
    (define-key map (kbd "w") #'worktrunk-list-copy-path)
    (define-key map (kbd "P") #'worktrunk-cleanup-preview)
    (define-key map (kbd "D") #'worktrunk-list-remove)
    (define-key map (kbd "m") #'worktrunk-list-merge)
    (define-key map (kbd "g") #'worktrunk-list-refresh)
    map)
  "Keymap for `worktrunk-list-mode'.")

(define-derived-mode worktrunk-list-mode tabulated-list-mode "Worktrunk"
  "Major mode for browsing wt worktrees.

\\{worktrunk-list-mode-map}"
  (setq-local tabulated-list-format
              [("Branch" 24 t)
               ("Cur" 3 nil)
               ("Status" 14 t)
               ("Ahead/Behind" 12 nil)
               ("Message" 36 t)
               ("HEAD" 8 nil)
               ("Path" 0 t)])
  (setq-local tabulated-list-padding 2)
  (setq-local revert-buffer-function #'worktrunk-list-refresh)
  (hl-line-mode 1)
  (tabulated-list-init-header))

(defvar-local worktrunk-list--origin nil
  "Primary or initial repository directory for this worktree list buffer.")
(defvar-local worktrunk-list--directories nil
  "Previously listed worktree directories, with the primary one first.")

(defconst worktrunk-list--operations
  '(("merge" . "Merging")
    ("rebase" . "Rebasing")
    ("cherry_pick" . "Cherry-picking")
    ("revert" . "Reverting")
    ("bisect" . "Bisecting"))
  "Alist of in-progress Git operations reported by wt and their labels.")

(defun worktrunk-list--status (item path)
  "Return the displayed status for ITEM with local PATH, if known.
A conflict outranks an operation in progress, which outranks the lock
and the working tree state.  An undetermined state is an empty string."
  (let* ((worktree (worktrunk--field 'worktree item))
         (changes (worktrunk--field 'changes worktree))
         (operation (worktrunk--text-field 'operation worktree))
         (locked (worktrunk--object-p (worktrunk--field 'locked worktree)))
         (flags '(staged modified untracked renamed deleted)))
    (cond
     ((not path) "No worktree")
     ((worktrunk--object-p (worktrunk--field 'prunable worktree)) "Prunable")
     ((eq (worktrunk--field 'conflicted changes) t) "Conflicted")
     (operation
      (or (cdr (assoc operation worktrunk-list--operations))
          (capitalize operation)))
     ((seq-some (lambda (flag) (eq (worktrunk--field flag changes) t)) flags)
      (if locked "Dirty, Locked" "Dirty"))
     (locked "Locked")
     ((seq-every-p
       (lambda (flag) (eq (worktrunk--field flag changes) :json-false))
       (cons 'conflicted flags))
      "Clean")
     (t ""))))

(defun worktrunk-list--status-face (status)
  "Return the face for STATUS in `worktrunk-list-mode', or nil."
  (pcase status
    ("" nil)
    ("Clean" 'worktrunk-status-clean)
    ((or "Dirty" "Dirty, Locked") 'worktrunk-status-dirty)
    ("Conflicted" 'worktrunk-status-conflicted)
    ("Locked" 'worktrunk-status-locked)
    ((or "Prunable" "No worktree") 'worktrunk-status-prunable)
    (_ 'worktrunk-status-operation)))

(defun worktrunk-list--divergence (item)
  "Return how far ITEM is ahead of and behind the default branch.
The result is an empty string when wt reports no counts."
  (let* ((relation (worktrunk--field 'default_branch item))
         (ahead (worktrunk--field 'ahead relation))
         (behind (worktrunk--field 'behind relation)))
    (if (and (integerp ahead) (integerp behind))
        (format "+%d/-%d" ahead behind)
      "")))

(defun worktrunk-list--entry (item)
  "Convert ITEM (a parsed JSON record) to a `tabulated-list' entry."
  (let* ((branch (worktrunk--text-field 'branch item))
         (path (worktrunk--item-path item))
         (head (worktrunk--field 'head item))
         (current (eq (worktrunk--field 'current (worktrunk--field 'worktree item)) t))
         (status (worktrunk-list--status item path))
         (status-face (worktrunk-list--status-face status))
         (clean-fields (mapcar (lambda (field)
                                 (replace-regexp-in-string "[[:cntrl:]]" " " field))
                               (list (or branch (if path "(detached)" "(no branch)"))
                                     (if current "*" "")
                                     status
                                     (worktrunk-list--divergence item)
                                     (or (worktrunk--text-field 'subject head) "")
                                     (or (worktrunk--text-field 'short_sha head) "")
                                     (or path "")))))
    (when current
      (setf (nth 1 clean-fields)
            (propertize (nth 1 clean-fields) 'face 'worktrunk-current)))
    (when status-face
      (setf (nth 2 clean-fields)
            (propertize (nth 2 clean-fields) 'face status-face)))
    (list (cons branch path)
          (vconcat clean-fields))))

(defun worktrunk-list--directory ()
  "Return a surviving directory from the displayed repository."
  (let ((current (and (stringp default-directory)
                      (not (string-match-p "\0" default-directory))
                      (not (worktrunk--file-name-quoted-p default-directory))
                      (not (file-remote-p default-directory))
                      (ignore-errors
                        (file-name-as-directory
                         (expand-file-name default-directory))))))
    (or (seq-find (lambda (path)
                    (and (worktrunk--local-absolute-path-p path)
                         (let ((file-name-handler-alist nil))
                           (file-directory-p path))))
                  (cons current worktrunk-list--directories))
        (user-error "No listed worktree directory remains; reopen the list from the repository"))))

(defun worktrunk-list--data ()
  "Read the worktree list from a surviving directory of its repository."
  (let ((default-directory (worktrunk-list--directory)))
    (cons default-directory (worktrunk--worktrees))))

(defun worktrunk-list--display (data)
  "Display DATA, a directory followed by the worktrees it reported."
  (let ((entries (mapcar #'worktrunk-list--entry (cdr data)))
        primary paths)
    (dolist (item (cdr data))
      (when-let* ((path (worktrunk--item-path item)))
        (let ((directory (file-name-as-directory path)))
          (if (eq (worktrunk--field 'main (worktrunk--field 'worktree item)) t)
              (push directory primary)
            (push directory paths)))))
    (let ((directories (delete-dups (append (nreverse primary) (nreverse paths)))))
      (setq default-directory (car data)
            worktrunk-list--directories directories
            worktrunk-list--origin (or (car directories) worktrunk-list--origin (car data))
            tabulated-list-entries entries))
    (tabulated-list-print t)))

(defun worktrunk-list-refresh (&optional _ignore-auto _noconfirm)
  "Reload the worktree list."
  (interactive)
  (worktrunk-list--display (worktrunk-list--data)))

(defun worktrunk-list--current-id ()
  "Return the branch and path on the current `worktrunk-list-mode' line."
  (or (tabulated-list-get-id)
      (user-error "No worktree at point")))

(defun worktrunk-list--current-prunable-p ()
  "Return non-nil when the row at point has Prunable status."
  (let ((entry (tabulated-list-get-entry)))
    (and (vectorp entry)
         (> (length entry) 2)
         (equal (substring-no-properties (aref entry 2)) "Prunable"))))

(defun worktrunk-list--checked-path (id)
  "Get the worktree path from ID, refusing to use a stale path."
  (let ((path (cdr id)))
    (when (and path (let ((file-name-handler-alist nil))
                      (not (file-directory-p path))))
      (user-error "Worktree moved or removed (press g to refresh)"))
    path))

(defun worktrunk-list--current-target ()
  "Return the worktree path or branch on the current line."
  (let ((id (worktrunk-list--current-id)))
    (or (worktrunk-list--checked-path id)
        (car id)
        (user-error "No worktree target at point"))))

(defun worktrunk-list--remove-target ()
  "Return the removal target for the current line, allowing prunable rows."
  (let ((id (worktrunk-list--current-id)))
    (if (worktrunk-list--current-prunable-p)
        (or (car id)
            (cdr id)
            (user-error "No worktree target at point"))
      (or (worktrunk-list--checked-path id)
          (car id)
          (user-error "No worktree target at point")))))

(defun worktrunk-list-switch ()
  "Switch to the worktree on the current line."
  (interactive)
  (let ((worktrunk--origin-list-buffer (current-buffer))
        (default-directory (worktrunk-list--directory)))
    (worktrunk-switch (worktrunk-list--current-target))))

(defun worktrunk-list-create ()
  "Prompt for a new worktree in the displayed repository."
  (interactive)
  (let ((worktrunk--origin-list-buffer (current-buffer))
        (default-directory (worktrunk-list--directory)))
    (call-interactively #'worktrunk-create)))

(defun worktrunk-list-find-file ()
  "Open the worktree on the current line in `dired'.
Fall back to `worktrunk-list-switch' when no path is recorded."
  (interactive)
  (let ((path (worktrunk-list--checked-path (worktrunk-list--current-id))))
    (if path
        (dired path)
      (worktrunk-list-switch))))

(defun worktrunk-list-copy-path ()
  "Copy the exact worktree path on the current line to the kill ring."
  (interactive)
  (let ((path (worktrunk-list--checked-path (worktrunk-list--current-id))))
    (unless path
      (user-error "No worktree path at point"))
    (kill-new path)
    (message "Copied worktree path")))

(defun worktrunk-list-remove (&optional force)
  "Remove the worktree on the current line.
With prefix arg or non-nil FORCE, pass --force."
  (interactive "P")
  (let* ((id (worktrunk-list--current-id))
         (target (worktrunk-list--remove-target))
         (removed-path (and (cdr id) (file-name-as-directory (cdr id))))
         (worktrunk--origin-list-buffer (current-buffer))
         (worktrunk--pending-removed-path removed-path)
         (default-directory (worktrunk-list--directory)))
    (when (worktrunk--confirm-remove target force)
      (worktrunk-remove target force))))

(defun worktrunk-list-merge ()
  "Merge the worktree on the current line into the default branch."
  (interactive)
  (let ((path (worktrunk-list--checked-path (worktrunk-list--current-id)))
        (worktrunk--origin-list-buffer (current-buffer)))
    (unless path
      (user-error "No worktree path at point"))
    (when (yes-or-no-p (format "Merge worktree %s into default branch? " path))
      (let* ((dir (file-name-as-directory path))
             (worktrunk--pending-removed-path dir)
             (default-directory dir))
        (worktrunk-merge)))))

(defun worktrunk-list--matches-directories-p (directories)
  "Return non-nil when the current list buffer shows one of DIRECTORIES."
  (and (derived-mode-p 'worktrunk-list-mode)
       (seq-intersection directories
                         (cons worktrunk-list--origin worktrunk-list--directories))))

;;;###autoload
(defun worktrunk-list ()
  "Display the worktrunk worktree list for the current directory."
  (interactive)
  (let* ((directory (worktrunk--current-directory))
         (default-directory directory)
         (items (worktrunk--worktrees))
         ;; Compare reported worktrees, not containment: a nested repository
         ;; lies inside the outer one but has its own list.
         (directories (or (seq-keep (lambda (item)
                                      (when-let* ((path (worktrunk--item-path item)))
                                        (file-name-as-directory path)))
                                    items)
                          (list directory)))
         (buffer (seq-find (lambda (candidate)
                             (with-current-buffer candidate
                               (worktrunk-list--matches-directories-p directories)))
                           (buffer-list))))
    (unless buffer
      (setq buffer (generate-new-buffer "*worktrunk-list*"))
      (with-current-buffer buffer
        (worktrunk-list-mode)
        (setq worktrunk-list--origin directory)))
    (with-current-buffer buffer
      (worktrunk-list--display (cons directory items)))
    (pop-to-buffer-same-window buffer)))

(defconst worktrunk--git-process-limit 4
  "Maximum number of concurrent Git processes in the cleanup preview.")

(defun worktrunk--start-unpushed-count (path stderr)
  "Start counting commits at PATH unreachable from remote-tracking refs.
Discard error output through the buffer STDERR."
  (let ((default-directory (file-name-as-directory path)))
    (make-process :name "worktrunk-git" :buffer nil :stderr stderr
                  :connection-type 'pipe :noquery t :sentinel #'ignore
                  :command '("git" "rev-list" "--count" "HEAD" "--not" "--remotes")
                  :filter (lambda (process string)
                            (process-put process 'worktrunk-output
                                         (concat (process-get process 'worktrunk-output)
                                                 string))))))

(defun worktrunk--finish-unpushed-count (process)
  "Wait for PROCESS and return its count, or nil when Git reported none."
  (while (or (accept-process-output process) (process-live-p process)))
  (let ((output (string-trim (or (process-get process 'worktrunk-output) ""))))
    (when (and (eq (process-status process) 'exit)
               (eq 0 (process-exit-status process))
               (string-match-p "\\`[0-9]+\\'" output))
      (string-to-number output))))

(defun worktrunk--unpushed-counts (paths)
  "Return an alist from each of PATHS to its number of unpushed commits.
Omit paths whose count Git cannot determine."
  (when (executable-find "git")
    (with-temp-buffer
      (let ((stderr (current-buffer))
            (queue (seq-filter #'file-directory-p paths))
            running counts)
        (unwind-protect
            (while (or queue running)
              (while (and queue (< (length running) worktrunk--git-process-limit))
                (let ((path (pop queue)))
                  (setq running
                        (nconc running
                               (list (cons path (worktrunk--start-unpushed-count
                                                 path stderr)))))))
              (pcase-let ((`(,path . ,process) (car running)))
                (when-let* ((count (worktrunk--finish-unpushed-count process)))
                  (push (cons path count) counts))
                (pop running)))
          (dolist (entry running)
            (delete-process (cdr entry))))
        counts))))

(defun worktrunk--cleanup-entry (item counts visiting)
  "Build a cleanup preview row for worktree ITEM.
COUNTS is the result of `worktrunk--unpushed-counts' and VISITING that
of `worktrunk--visiting-buffers'."
  (when-let* ((path (worktrunk--item-path item)))
    (let* ((tree (worktrunk--field 'worktree item))
           (branch (worktrunk--text-field 'branch item))
           (sha (worktrunk--text-field 'sha (worktrunk--field 'head item)))
           (status (worktrunk-list--status item path))
           (count (cdr (assoc path counts)))
           (buffers (worktrunk--buffers-in-directory path visiting))
           (modified (seq-filter #'buffer-modified-p buffers))
           (reason (cond
                    (modified "UNSAVED")
                    ((eq t (worktrunk--field 'main tree)) "Main")
                    ((eq t (worktrunk--field 'current tree)) "Current")
                    ((not (equal status "Clean")) "Check Git")
                    ((not (and count sha)) "Unknown")
                    ((> count 0) "Unpushed")))
           (names (mapconcat
                   (lambda (buf)
                     (if (memq buf modified)
                         (propertize (concat "* " (buffer-name buf)) 'face 'warning)
                       (buffer-name buf)))
                   buffers ", ")))
      (list (list path branch sha reason)
            (vector (if reason (propertize reason 'face 'warning) "Ready")
                    (if (string-empty-p status) "Unknown" status)
                    (if count (number-to-string count) "?")
                    (replace-regexp-in-string "[[:cntrl:]]" " " (or branch "(detached)"))
                    (replace-regexp-in-string "[[:cntrl:]]" " "
                                              (concat path "   " names)))))))

(defun worktrunk--cleanup-entries ()
  "Collect preview entries for all local worktrees."
  (let* ((items (worktrunk--worktrees))
         (counts (worktrunk--unpushed-counts
                  (delq nil (mapcar #'worktrunk--item-path items))))
         ;; Read buffer state last, since waiting for Git can run timers.
         (visiting (worktrunk--visiting-buffers)))
    (seq-keep (lambda (item) (worktrunk--cleanup-entry item counts visiting))
              items)))

(defun worktrunk-cleanup-refresh (&optional _ignore-auto _noconfirm)
  "Recheck all worktrees in the cleanup preview."
  (interactive)
  (setq tabulated-list-entries (worktrunk--cleanup-entries))
  (tabulated-list-print t))

(defun worktrunk-cleanup-remove ()
  "Confirm removal of the ready worktree at point and recheck it."
  (interactive)
  (let* ((id (worktrunk-list--current-id))
         (path (car id))
         (reason (nth 3 id)))
    (when reason
      (user-error "Removal blocked (%s).  Press g to recheck" reason))
    (when (worktrunk--confirm-remove path nil)
      (worktrunk-cleanup-refresh)
      (unless (and (assoc id tabulated-list-entries)
                   (not (seq-some #'buffer-modified-p
                                  (worktrunk--buffers-in-directory path))))
        (user-error "Worktree changed.  Review the refreshed preview"))
      (let ((worktrunk--pending-removed-path (file-name-as-directory path)))
        (worktrunk-remove path)))))

(defvar worktrunk-cleanup-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "D") #'worktrunk-cleanup-remove)
    (define-key map (kbd "s") #'forward-line)
    (define-key map (kbd "g") #'worktrunk-cleanup-refresh)
    map)
  "Keymap for `worktrunk-cleanup-mode'.")

(define-derived-mode worktrunk-cleanup-mode tabulated-list-mode "Worktrunk Cleanup"
  "Review worktrees before removing them.
\\{worktrunk-cleanup-mode-map}"
  (setq-local tabulated-list-format
              [("Removal" 12 t) ("Git" 15 t) ("Unpushed" 9 nil)
               ("Branch" 24 t) ("Path and buffers (* unsaved)" 0 nil)])
  (setq-local revert-buffer-function #'worktrunk-cleanup-refresh)
  (setq-local mode-line-process "  D remove   s skip   g refresh   q quit")
  (tabulated-list-init-header))

;;;###autoload
(defun worktrunk-cleanup-preview ()
  "Preview worktree cleanup and flag unsaved buffers and local changes."
  (interactive)
  (let* ((default-directory (worktrunk--current-directory))
         (entries (worktrunk--cleanup-entries))
         (buffer (generate-new-buffer "*worktrunk-cleanup*")))
    (with-current-buffer buffer
      (worktrunk-cleanup-mode)
      (setq tabulated-list-entries entries)
      (tabulated-list-print))
    (pop-to-buffer-same-window buffer)))

(provide 'worktrunk)

;;; worktrunk.el ends here
