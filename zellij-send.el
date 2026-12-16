;;; zellij-send.el --- Send text to zellij sessions from Emacs -*- lexical-binding: t -*-

;; Copyright (C) 2026 桂市兵衛
;; SPDX-License-Identifier: GPL-3.0-or-later
;; Author: 桂市兵衛
;; Version: 0.1.0
;; Package-Requires: ((emacs "28.1") (transient "0.4"))
;; URL: https://github.com/ichibeikatura/zellij-send.el

;;; Commentary:

;; Emacs から zellij セッションに日本語文字列を送る拡張。
;; M-x zellij-send でセッション選択、C-c C-c で送信、C-c C-a でメニュー。
;;
;; ファイルの構成（依存は上から下の一方向）:
;;   zellij-send.el          入口。セッションの選択と作成
;;   zellij-send-ui.el       黒板バッファ・メニュー・公開 API
;;   zellij-send-claude.el   Claude Code 専用の機能
;;   zellij-send-core.el     zellij の呼び出し・状態・送受信
;;   zellij-send-parse.el    画面と transcript の解析
;; `(require 'zellij-send)' だけで全部読み込まれる。

;;; Code:

(require 'zellij-send-ui)

;;; エントリポイント

;; ここに置くのは「どのディレクトリに、どのコマンドで、どの名前で」を尋ねる
;; 部分だけ。セッションを作る・繋ぐ処理は下の層の公開 API
;; （`zellij-send-spawn-session' / `zellij-send-attach-session'）にある。

(defun zellij-send--prompt-session-dir ()
  "作業ディレクトリをユーザーに選択させ、末尾スラッシュなしの絶対パスを返す。
無いディレクトリは受け付けない（打ち間違いのまま作らせない）。"
  (directory-file-name
   (expand-file-name
    (read-directory-name "作業ディレクトリ: " default-directory nil t))))

(defun zellij-send--prompt-command (&optional default)
  "起動するコマンドを尋ねる。DEFAULT（既定は `zellij-send-default-command'）が初期値。
候補は `zellij-send-agents' の名前だが、一覧に無いコマンドも入力できる。
ミニバッファ入力を含むため、プロセス sentinel の中から呼ばないこと。"
  (let* ((default (or default zellij-send-default-command))
         (input (string-trim
                 (completing-read (format "Command (default %s): " default)
                                  (mapcar #'car zellij-send-agents)
                                  nil nil nil nil default))))
    (if (string-empty-p input) default input)))

(defun zellij-send--session-base (session)
  "SESSION 名から末尾 2 桁の連番を取り除いた基底名を返す。
連番が無ければ SESSION をそのまま返す。
桁数を 2 に固定しているのは `zellij-send--numbered-session-name' が
必ず 2 桁で作るため。数字を貪欲に剥がすと `project200'（= project2 の
1 体目）の基底名が `project' になってしまう。"
  (if (string-match "\\`\\(.+\\)[0-9][0-9]\\'" session)
      (match-string 1 session)
    session))

;; 2026-11-19 実測（zellij 0.46.0）: `.' で始まるセッション名は内部用のソケットと
;; みなされ、`list-sessions' に出ず、`--session' でも見つからない（"There is no
;; active session!"）。サーバだけは立つので、作った直後から操作できない孤児になる
;; （`~/.emacs.d' から作った `.emacs.d00'）。
(defun zellij-send--dir-session-base (dir)
  "ディレクトリ DIR の名前から、セッション名の基底名を作る。
先頭の `.' は取り除く（`~/.emacs.d' → `emacs.d'）。取り除いて空なら \"session\"。"
  (let ((name (replace-regexp-in-string
               "\\`\\.+" "" (file-name-nondirectory (directory-file-name dir)))))
    (if (string-empty-p name) "session" name)))

(defun zellij-send--numbered-session-name (base taken)
  "BASE に 2 桁の連番を付け、TAKEN に無い最小の名前を返す。
同じプロジェクトで複数のエージェントを立てるための命名
\(`myproj00' / `myproj01' …)。1 体目から連番を付ける。"
  (let ((n 0))
    (while (member (format "%s%02d" base n) taken)
      (setq n (1+ n)))
    (format "%s%02d" base n)))

(defun zellij-send--taken-session-names (&optional sessions)
  "使用済みセッション名のリストを返す。
SESSIONS（zellij から取った一覧）に加え、黒板バッファが握っている
セッション名も含める。作成直後でまだ `list-sessions' に出ていない
セッションと衝突しないようにするため。"
  (delete-dups
   (append (copy-sequence sessions)
           (mapcar #'zellij-send-session-name (zellij-send-sessions)))))

(defun zellij-send--spawn-and-show (session dir command)
  "SESSION を DIR に COMMAND で作り（`zellij-send-spawn-session'）、黒板を表示する。
タイマーから呼ばれるので、作れなかった理由（`user-error'）はメッセージで出す
（そのままだと「Error running timer ...」に包まれて出る）。"
  (condition-case err
      (progn
        (switch-to-buffer (zellij-send-spawn-session session dir command))
        (goto-char (point-max)))
    (user-error (message "%s" (error-message-string err)))))

(defun zellij-send--create-new-session (known-sessions)
  "作業ディレクトリと起動するコマンドを尋ね、新しい zellij セッションを作る。
セッション名はディレクトリ名 + 2 桁の連番（`myproj00'）。
KNOWN-SESSIONS は連番を決めるための既存セッション名リスト。"
  (let* ((dir (zellij-send--prompt-session-dir))
         (command (zellij-send--prompt-command))
         (session (zellij-send--numbered-session-name
                   (zellij-send--dir-session-base dir)
                   (zellij-send--taken-session-names known-sessions))))
    (zellij-send--spawn-and-show session dir command)))

(defun zellij-send-add-agent (&optional ask)
  "同じディレクトリにもう 1 体エージェントを立ち上げる。
いまの黒板バッファの作業ディレクトリと基底名を引き継ぎ、空いている
連番（`myproj00' → `myproj01'）で新しい zellij セッションを作る。
セッションは 1 体につき 1 つなので、送信・subscribe・`zellij-send-quit'
はいずれも既存のまま各バッファ単位で効く。

コマンドはいまのバッファと同じものを引き継ぐ。ASK
（\\[universal-argument]）を付けると別のコマンド（codex など）を選べる。"
  (interactive "P")
  (let* ((name (or (zellij-send-session-name (current-buffer))
                   (user-error "zellij-send バッファ外では使えません")))
         (base (zellij-send--session-base name))
         (dir (directory-file-name (expand-file-name default-directory)))
         (current (or (zellij-send-session-command (current-buffer))
                      zellij-send-default-command))
         ;; ミニバッファは sentinel に入る前に済ませる
         (command (if ask (zellij-send--prompt-command current) current)))
    (message "セッション一覧を取得中...")
    (zellij-send-list-sessions
     (lambda (result)
       (pcase result
         (`(:ok ,sessions)
          (let ((session (zellij-send--numbered-session-name
                          base (zellij-send--taken-session-names sessions))))
            ;; sentinel の中でバッファを切り替えない（`zellij-send' と同じ約束）。
            (run-at-time 0 nil #'zellij-send--spawn-and-show session dir command)))
         (`(:failed ,reason) (message "%s" reason)))))))

(defun zellij-send--connect-existing-session (session)
  "既存 SESSION 用の黒板バッファを開く。
cwd と pane-id は zellij から取得するので、ディレクトリは尋ねない
\(`zellij-send-attach-session' 参照)。pane-id が取れなかった
場合のみ focused pane 送信になり、ターミナルでの attach が要る。
黒板が既にあれば、それを開いて subscribe を確かめるだけ。"
  (let* ((known (zellij-send-session-buffer session))
         ;; バッファ生成は同期。cwd と pane-id は後から非同期で埋まる。
         (buf (zellij-send-attach-session
               session
               (unless known
                 (lambda (buf)
                   (when (buffer-live-p buf)
                     (let ((pane-id (zellij-send-session-pane-id buf)))
                       (message "セッション [%s] に接続しました%s" session
                                (if pane-id
                                    (format " (%s)" pane-id)
                                  "（pane-id 不明: ターミナルで attach が必要です）")))))))))
    (switch-to-buffer buf)
    (goto-char (point-max))))

(defun zellij-send--select-session (sessions)
  "SESSIONS からセッションを選ばせ、対応するバッファを開く。
ミニバッファ入力を含むため、プロセス sentinel の中から直接呼ばないこと
\(`zellij-send' 参照)。"
  (let* ((choices (append sessions (list "[New]")))
         (choice (completing-read "Session: " choices nil t)))
    (if (string= choice "[New]")
        (zellij-send--create-new-session sessions)
      (zellij-send--connect-existing-session choice))))

;;;###autoload
(defun zellij-send ()
  "zellij セッションを選択して入力バッファを開く。"
  (interactive)
  ;; 消えたセッションの黒板を片付ける監視は、ダッシュボードを開かなくても
  ;; 動かす（`zellij-send-start-session-watch'）。黒板がすべて消えたら止まる。
  ;; 未接続のセッションへの自動接続は `zellij-send-auto-connect'（既定 nil）
  (zellij-send-start-session-watch)
  (message "セッション一覧を取得中...")
  (zellij-send-list-sessions
   (lambda (result)
     (pcase result
       (`(:ok ,sessions)
        ;; コールバックはプロセス sentinel の中で走る。sentinel 内では
        ;; quit が抑止されるため、そのままミニバッファ入力を行うと C-g が
        ;; 効かない・入力が壊れる。タイマーで sentinel を抜けてから聞く。
        (run-at-time 0 nil #'zellij-send--select-session sessions))
       (`(:failed ,reason) (message "%s" reason))))))

;;; エージェントの切り替え

;; 並びは黒板を作った順に固定する。`buffer-list' の順（最近使った順）だと、
;; 切り替えるたびに並びが変わって 2 つの間を往復してしまう。新しく繋いだ
;; 黒板は必ず末尾に付くので、一巡の続きとしてそのまま次へ進める。

(defvar zellij-send--agent-lap nil
  "`zellij-send-next-agent' が今の一巡で表示した黒板のリスト（先頭が最後）。
先頭がカレントの黒板でなければ、一巡はそこから数え直す。")

(defun zellij-send--agent-ring ()
  "生きている黒板を、作った順に並べて返す。"
  (seq-sort-by (lambda (buf)
                 (or (buffer-local-value 'zellij-send--created-at buf) 0))
               #'< (zellij-send-sessions)))

(defun zellij-send--agent-neighbor (ring here step)
  "RING の中で HERE から STEP だけ進んだ要素を返す。端では反対側へ回る。"
  (nth (mod (+ (seq-position ring here #'eq) step) (length ring)) ring))

(defun zellij-send--agent-show (buf)
  "黒板 BUF を選択中のウィンドウに表示し、一巡の記録に足す。"
  ;; 前にこのウィンドウで見ていた位置には戻さない。隠れている間の受信で
  ;; 黒板は書き直されていて、その位置は先頭に潰れている。バッファの point は
  ;; 受信が保っている（末尾を追う。`zellij-send--update-buffer-1'）
  (let ((switch-to-buffer-preserve-window-point nil))
    (switch-to-buffer buf))
  ;; 末尾にいるなら最下段を窓の下端に合わせる。待機中の黒板には次の受信が
  ;; 来ないので、ここで合わせないと下半分が空いたままになる
  (when (= (point) (point-max))
    (recenter -1))
  (push buf zellij-send--agent-lap)
  (let ((ring (zellij-send--agent-ring)))
    (message "[%d/%d] %s" (1+ (seq-position ring buf #'eq)) (length ring)
             (zellij-send-session-name buf))))

;;;###autoload
(defun zellij-send-next-agent ()
  "次のエージェントの黒板に切り替える。
まず Emacs にある黒板を作った順に回る。一巡したら、黒板の無い起動中の
zellij セッションに 1 つ接続して表示する（呼ぶたびに次の 1 つ）。
それも無くなったら先頭に戻る。黒板の外で呼ぶと、最後に使った黒板を表示する。"
  (interactive)
  (zellij-send-start-session-watch)
  (let* ((ring (zellij-send--agent-ring))
         (here (car (memq (current-buffer) ring))))
    (unless (and here (eq here (car zellij-send--agent-lap)))
      (setq zellij-send--agent-lap (and here (list here))))
    (cond
     ((and ring (null here))
      (zellij-send--agent-show (car (zellij-send-sessions))))
     ((seq-difference ring zellij-send--agent-lap #'eq)
      (zellij-send--agent-show (zellij-send--agent-neighbor ring here 1)))
     (t
      (let ((win (selected-window))
            (origin (current-buffer)))
        (message "未接続のセッションを確認中...")
        (zellij-send-list-sessions
         (lambda (result)
           ;; sentinel の中でバッファを切り替えない（`zellij-send' と同じ約束）
           (run-at-time 0 nil #'zellij-send--agent-lap-end
                        result win origin))))))))

(defun zellij-send--agent-lap-end (result win origin)
  "一巡した後の続き。未接続のセッションに繋ぐか、次の黒板へ回る。
RESULT は `zellij-send-list-sessions' の結果。問い合わせの間に WIN から
離れたか、WIN が ORIGIN 以外を映していたら何もしない（連打で 2 回
問い合わせたときに 2 つ進んだり、別の作業中に画面を奪ったりしないため）。"
  (when (and (eq win (selected-window))
             (eq origin (window-buffer win)))
    (let ((new (and (eq (car result) :ok)
                    (car (seq-difference (cadr result)
                                         (zellij-send--connected-sessions)))))
          (ring (zellij-send--agent-ring)))
      (cond
       (new
        (zellij-send--connect-existing-session new)
        (push (window-buffer win) zellij-send--agent-lap)
        (message "セッションに接続中: %s" new))
       ((cdr ring)
        (setq zellij-send--agent-lap nil)
        (zellij-send--agent-show (zellij-send--agent-neighbor ring origin 1)))
       ((eq (car result) :ok)
        (message (if ring "ほかに起動中のセッションはありません"
                   "起動中のセッションがありません。M-x zellij-send で作れます"))))
      (when (eq (car result) :failed)
        (message "%s" (cadr result))))))

;;;###autoload
(defun zellij-send-previous-agent ()
  "前のエージェントの黒板に切り替える。
Emacs にある黒板の間だけを、`zellij-send-next-agent' と逆の順に回る。
未接続のセッションには接続しない。黒板の外で呼ぶと、最後に使った黒板を
表示する。`zellij-send-next-agent' の一巡は、戻った先から数え直す。"
  (interactive)
  (let* ((ring (or (zellij-send--agent-ring)
                   (user-error "黒板がありません。M-x zellij-send で開いてください")))
         (here (car (memq (current-buffer) ring))))
    (setq zellij-send--agent-lap nil)
    (zellij-send--agent-show
     (if here
         (zellij-send--agent-neighbor ring here -1)
       (car (zellij-send-sessions))))))

;; コマンドがこの層にあるので、割り当てもここで足す（-ui から上の層を参照しない）
(define-key zellij-send-mode-map (kbd "C-c C-n") #'zellij-send-next-agent)
(define-key zellij-send-mode-map (kbd "C-c C-p") #'zellij-send-previous-agent)

(provide 'zellij-send)

;;; zellij-send.el ends here
