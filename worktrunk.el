;;; worktrunk.el --- Worktrunk integration  -*- lexical-binding: t; -*-

;; Copyright (C) 2024  Naoya Yamashita

;; Author: Naoya Yamashita <conao3@gmail.com>
;; Version: 0.0.1
;; Keywords: convenience
;; Package-Requires: ((emacs "26.1"))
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
;; (https://github.com/max-sixty/worktrunk).  Interactive subcommands
;; run inside an Emacs terminal buffer; the backend is selectable via
;; `worktrunk-terminal-backend' and defaults to `shell-mode'.


;;; Code:

(require 'comint)
(require 'dired)
(require 'json)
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
  :link '(url-link :tag "Github" "https://github.com/conao3/worktrunk.el"))

(defcustom worktrunk-executable "wt"
  "Path to the `wt' executable."
  :group 'worktrunk
  :type 'string)

(defcustom worktrunk-terminal-backend 'shell
  "Terminal backend used to run interactive `wt' subcommands.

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
Called with one string argument: the `wt' subcommand."
  :group 'worktrunk
  :type 'function)

(defun worktrunk-default-buffer-name (subcommand)
  "Return the default terminal buffer name for SUBCOMMAND."
  (format "*worktrunk %s*" subcommand))

(defun worktrunk--executable ()
  "Find the configured executable or report an actionable error."
  (or (executable-find worktrunk-executable)
      (user-error "Worktrunk executable not found: %s" worktrunk-executable)))

(defun worktrunk--call (&rest args)
  "Run `wt' synchronously with ARGS and return stdout."
  (let ((program (worktrunk--executable))
        (stderr (make-temp-file "worktrunk-stderr-")))
    (unwind-protect
        (with-temp-buffer
          (let ((status (apply #'process-file program nil
                               (list (current-buffer) stderr) nil args)))
            (unless (eq status 0)
              (goto-char (point-max))
              (insert-file-contents stderr)
              (user-error "Worktrunk %s failed (exit %s): %s" (car args) status
                          (string-trim (buffer-string))))
            (buffer-string)))
      (delete-file stderr))))

(defun worktrunk--call-json (&rest args)
  "Run `wt' with ARGS and parse stdout as JSON."
  (let ((json-array-type 'vector)
        (json-object-type 'alist)
        (json-key-type 'symbol)
        (json-null nil))
    (let ((output (apply #'worktrunk--call args)))
      (condition-case err
          (json-read-from-string output)
        (json-error
         (user-error "Invalid Worktrunk JSON: %s" (error-message-string err)))))))

(defun worktrunk--shell-command (program args)
  "Quote PROGRAM and ARGS for the POSIX shell used by Vterm."
  (mapconcat (lambda (arg)
               (concat "'" (replace-regexp-in-string "'" "'\\''" arg t t) "'"))
             (cons program args) " "))

(defun worktrunk--run-in-terminal (subcommand &rest args)
  "Run `wt SUBCOMMAND ARGS...' through `worktrunk-terminal-backend'."
  (let* ((handler (alist-get worktrunk-terminal-backend
                             '((shell . worktrunk--run-shell)
                               (term . worktrunk--run-term)
                               (vterm . worktrunk--run-vterm)
                               (eat . worktrunk--run-eat))))
         (program (worktrunk--executable))
         (directory default-directory)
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
            (setq directive (make-temp-file "worktrunk-cd-")))
          (setenv "WORKTRUNK_DIRECTIVE_CD_FILE" directive)
          (setenv "WORKTRUNK_DIRECTIVE_EXEC_FILE" nil)
          (with-current-buffer buffer
            (setq default-directory directory))
          (pop-to-buffer buffer)
          (with-current-buffer buffer
            (delay-mode-hooks
              (funcall handler buffer program (cons subcommand args))))
          (let* ((process (get-buffer-process buffer))
                 (sentinel (process-sentinel process)))
            (set-process-sentinel
             process (lambda (proc event)
                       (when (memq (process-status proc) '(exit signal))
                         (worktrunk--terminal-finished
                          proc event sentinel subcommand directive))))
            (with-current-buffer buffer
              (add-hook 'kill-buffer-hook #'worktrunk--cancel-terminal nil t)
              (setq started t)
              (run-mode-hooks)))
          buffer)
      (unless started
        (when (buffer-live-p buffer)
          (kill-buffer buffer))
        (when directive
          (delete-file directive))))))

(defun worktrunk--cancel-terminal ()
  "Stop the Worktrunk process when its terminal buffer is killed."
  (let ((process (get-buffer-process (current-buffer))))
    (when process
      (process-put process 'worktrunk-cancelled t)
      (delete-process process))))

(defun worktrunk--terminal-finished (process event sentinel subcommand directive)
  "Handle PROCESS exit EVENT, its SENTINEL and the SUBCOMMAND's cd DIRECTIVE."
  (let ((status (process-exit-status process))
        (buffer (process-buffer process))
        (success (and (eq (process-status process) 'exit)
                      (zerop (process-exit-status process))))
        (cancelled (process-get process 'worktrunk-cancelled))
        destination)
    (set-process-sentinel process sentinel)
    (when directive
      (unwind-protect
          (when (and success (not cancelled) (buffer-live-p buffer))
            (with-temp-buffer
              (insert-file-contents directive)
              (setq destination (buffer-string))))
        (delete-file directive)))
    (when sentinel
      (funcall sentinel process event))
    (when (and (not cancelled) (buffer-live-p buffer))
      (cond
       ((not success)
        (message "Worktrunk %s failed (status %s). See %s"
                 subcommand status (buffer-name buffer)))
       ((and destination (file-name-absolute-p destination)
             (file-directory-p destination))
        (with-current-buffer buffer
          (setq default-directory (file-name-as-directory destination)))
        (when (and (equal subcommand "switch")
                   (eq (window-buffer (selected-window)) buffer))
          (save-current-buffer
            (dired destination))))))))

(defun worktrunk--run-shell (buffer program args)
  "Run PROGRAM with ARGS in the `shell-mode' BUFFER."
  (require 'shell)
  (let ((process-connection-type t))
    (let (comint-exec-hook)
      (apply #'make-comint-in-buffer "worktrunk" buffer program nil args))
    (with-current-buffer buffer
      (shell-mode)
      (run-mode-hooks 'comint-exec-hook))))

(defun worktrunk--run-term (buffer program args)
  "Run PROGRAM with ARGS in the `term-mode' BUFFER."
  (require 'term)
  (with-current-buffer buffer
    (term-mode)
    (term-exec buffer "worktrunk" program nil args)
    (term-char-mode)))

(defun worktrunk--run-vterm (buffer program args)
  "Run PROGRAM with ARGS in the Vterm BUFFER."
  (unless (require 'vterm nil t)
    (user-error "Package `vterm' is not available"))
  (let ((vterm-shell (worktrunk--shell-command program args))
        (vterm-kill-buffer-on-exit nil))
    (with-current-buffer buffer
      (vterm-mode))))

(defun worktrunk--run-eat (buffer program args)
  "Run PROGRAM with ARGS in the Eat BUFFER."
  (unless (require 'eat nil t)
    (user-error "Package `eat' is not available"))
  (let ((eat-kill-buffer-on-exit nil))
    (with-current-buffer buffer
      (eat-mode)
      (eat-exec buffer "worktrunk" "/usr/bin/env" nil (cons program args)))))

(defun worktrunk--worktrees (&optional with-branches with-remotes)
  "Return parsed `wt list --format=json' items.
With WITH-BRANCHES, include branches without worktrees.  With
WITH-REMOTES, include remote-only branches."
  (let ((data (apply #'worktrunk--call-json "list" "--format=json"
                     (append (when with-branches '("--branches"))
                             (when with-remotes '("--remotes"))))))
    (cond
     ((vectorp data) (append data nil))
     ((and (listp data) (eq (alist-get 'schema data) 2)
           (vectorp (alist-get 'items data)))
      (append (alist-get 'items data) nil))
     (t (user-error "Unsupported Worktrunk list JSON format")))))

(defun worktrunk--branch-names (&optional with-branches with-remotes)
  "Return branch names reported by `wt list'.
WITH-BRANCHES and WITH-REMOTES are forwarded to `worktrunk--worktrees'."
  (delq nil
        (mapcar (lambda (entry) (alist-get 'branch entry))
                (worktrunk--worktrees with-branches with-remotes))))

(defun worktrunk--read-branch (prompt &optional with-branches with-remotes default)
  "Read a branch name with completion using PROMPT.
WITH-BRANCHES and WITH-REMOTES toggle additional listings.  DEFAULT
is offered as the initial input."
  (completing-read prompt
                   (worktrunk--branch-names with-branches with-remotes)
                   nil nil nil nil default))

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
  (when (string-empty-p branch)
    (user-error "A branch or worktree path is required"))
  (when (and (string-prefix-p "-" branch)
             (or create (not (equal branch "-"))))
    (user-error "Invalid branch or worktree path: %s" branch))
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

;;;###autoload
(defun worktrunk-remove (branch &optional force)
  "Remove the worktree for BRANCH.
With prefix arg or non-nil FORCE, pass `--force'."
  (interactive
   (list (worktrunk--read-branch "Remove branch: ")
         current-prefix-arg))
  (when (string-empty-p branch)
    (user-error "A branch or worktree path is required"))
  (let ((args (list "--foreground" "--" branch)))
    (when force (setq args (cons "--force" args)))
    (apply #'worktrunk--run-in-terminal "remove" args)))

;;;###autoload
(defun worktrunk-merge (&optional target)
  "Merge the current branch into TARGET.
TARGET defaults to the repository's default branch."
  (interactive
   (list (let ((b (worktrunk--read-branch
                   "Merge into (empty for default): " nil nil "")))
           (and (not (string-empty-p b)) b))))
  (apply #'worktrunk--run-in-terminal
         "merge"
         (when target (list "--" target))))

;;;###autoload
(defun worktrunk-step-commit ()
  "Run `wt step commit'."
  (interactive)
  (worktrunk--run-in-terminal "step" "commit"))

;;;###autoload
(defun worktrunk-step-squash ()
  "Run `wt step squash'."
  (interactive)
  (worktrunk--run-in-terminal "step" "squash"))

;;;###autoload
(defun worktrunk-step-rebase ()
  "Run `wt step rebase'."
  (interactive)
  (worktrunk--run-in-terminal "step" "rebase"))

;;;###autoload
(defun worktrunk-step-push ()
  "Run `wt step push'."
  (interactive)
  (worktrunk--run-in-terminal "step" "push"))

;;;###autoload
(defun worktrunk-step-diff ()
  "Run `wt step diff'."
  (interactive)
  (worktrunk--run-in-terminal "step" "diff"))

(defvar worktrunk-list-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'worktrunk-list-find-file)
    (define-key map (kbd "s") #'worktrunk-list-switch)
    (define-key map (kbd "c") #'worktrunk-create)
    (define-key map (kbd "D") #'worktrunk-list-remove)
    (define-key map (kbd "m") #'worktrunk-list-merge)
    (define-key map (kbd "g") #'worktrunk-list-refresh)
    map)
  "Keymap for `worktrunk-list-mode'.")

(define-derived-mode worktrunk-list-mode tabulated-list-mode "Worktrunk"
  "Major mode for browsing wt worktrees."
  (setq tabulated-list-format
        [("Branch" 28 t)
         ("Cur" 3 nil)
         ("HEAD" 10 nil)
         ("Path" 50 t)
         ("Message" 0 t)])
  (setq tabulated-list-padding 2)
  (tabulated-list-init-header))

(defvar-local worktrunk-list--origin nil)
(defvar-local worktrunk-list--main-directory nil)

(defun worktrunk-list--entry (item)
  "Convert ITEM (a parsed JSON record) to a `tabulated-list' entry."
  (let* ((branch (alist-get 'branch item))
         (worktree (alist-get 'worktree item))
         (path (or (alist-get 'path worktree) (alist-get 'path item)))
         (head (or (alist-get 'head item) (alist-get 'commit item)))
         (short (or (alist-get 'short_sha head) ""))
         (subject (or (alist-get 'subject head) (alist-get 'message head) ""))
         (current (or (alist-get 'current worktree) (alist-get 'is_current item))))
    (list (cons branch path)
          (vconcat (mapcar (lambda (field)
                            (replace-regexp-in-string "[[:cntrl:]]" " " field))
                          (list (or branch "(detached)") (if (eq current t) "*" "")
                                short (or path "") subject))))))

(defun worktrunk-list--data ()
  "Read the worktree list from a surviving directory of its repository."
  (let ((default-directory
         (if (or (file-directory-p default-directory)
                 (not worktrunk-list--main-directory))
             default-directory
           worktrunk-list--main-directory)))
    (cons default-directory (worktrunk--worktrees))))

(defun worktrunk-list--display (data)
  "Display DATA, a directory followed by the worktrees it reported."
  (let ((items (cdr data)))
    (setq default-directory (car data))
    (dolist (item items)
      (let* ((worktree (alist-get 'worktree item))
             (path (or (alist-get 'path worktree) (alist-get 'path item))))
        (when (and path (or (eq (alist-get 'main worktree) t)
                           (eq (alist-get 'is_main item) t)))
          (setq worktrunk-list--main-directory (file-name-as-directory path)))))
    (setq tabulated-list-entries (mapcar #'worktrunk-list--entry items))
    (tabulated-list-print t)))

(defun worktrunk-list-refresh ()
  "Reload the worktree list."
  (interactive)
  (worktrunk-list--display (worktrunk-list--data)))

(defun worktrunk-list--current-id ()
  "Return the branch and path on the current `worktrunk-list-mode' line."
  (or (tabulated-list-get-id)
      (user-error "No worktree at point")))

(defun worktrunk-list--current-target ()
  "Return the worktree path or branch on the current line."
  (let* ((id (worktrunk-list--current-id))
         (path (cdr id)))
    (when (and path (not (file-directory-p path)))
      (user-error "Worktree moved or removed (press g to refresh)"))
    (or path (car id) (user-error "No worktree target at point"))))

(defun worktrunk-list-switch ()
  "Switch to the worktree on the current line."
  (interactive)
  (worktrunk-switch (worktrunk-list--current-target)))

(defun worktrunk-list-find-file ()
  "Open the worktree on the current line in `dired'.
Fall back to `worktrunk-list-switch' when no path is recorded."
  (interactive)
  (let ((path (cdr (worktrunk-list--current-id))))
    (if path
        (dired path)
      (worktrunk-list-switch))))

(defun worktrunk-list-remove ()
  "Remove the worktree on the current line."
  (interactive)
  (let ((target (worktrunk-list--current-target)))
    (when (yes-or-no-p (format "Remove worktree for `%s'? " target))
      (worktrunk-remove target))))

(defun worktrunk-list-merge ()
  "Merge the worktree on the current line into the default branch."
  (interactive)
  (let ((path (cdr (worktrunk-list--current-id))))
    (unless (and path (file-directory-p path))
      (user-error "No accessible worktree at point"))
    (when (yes-or-no-p (format "Merge worktree %s into default branch? " path))
      (let ((default-directory (file-name-as-directory path)))
        (worktrunk-merge)))))

;;;###autoload
(defun worktrunk-list ()
  "Display the worktrunk worktree list for the current directory."
  (interactive)
  (let* ((directory default-directory)
         (buffer (seq-find (lambda (candidate)
                             (with-current-buffer candidate
                               (equal worktrunk-list--origin directory)))
                           (buffer-list))))
    (if buffer
        (with-current-buffer buffer
          (worktrunk-list-refresh))
      (let ((data (cons directory (worktrunk--worktrees))))
        (setq buffer (generate-new-buffer "*worktrunk-list*"))
        (with-current-buffer buffer
          (worktrunk-list-mode)
          (setq worktrunk-list--origin directory)
          (worktrunk-list--display data))))
    (pop-to-buffer buffer)))

(provide 'worktrunk)

;;; worktrunk.el ends here
