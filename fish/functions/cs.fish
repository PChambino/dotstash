# List, jump to, and reopen the Claude sessions living in tmux panes.
#
# Live rows come from claude-sessions; after a reboot there are none, and -r
# reopens the last state in the history tmux-claude-status keeps.
function cs -d "list, jump to, or reopen Claude sessions"
    argparse -X 2 h/help p/pick r/restore 'from=' colours park unpark menu -- $argv
    or return 1

    if set -q _flag_help
        printf '%s\n' \
            'cs              list the Claude sessions running in tmux' \
            'cs <name>       jump to the pane running the matching session' \
            'cs -p           pick a session with fzf, and jump to it' \
            'cs -p <name>    pick among the matching ones' \
            'cs -r           reopen the previous server\'s sessions' \
            'cs -r <name>    reopen only the matching ones' \
            'cs --from file  reopen from a snapshot file, e.g. one in history/' \
            'cs --park [s]   save the Claude sessions of tmux session s, and close it' \
            'cs --unpark s   reopen a parked session' \
            'cs --menu       the park/unpark menu, as tmux prefix X shows it' \
            'cs --colours    show the status colours'
        return 0
    end

    if set -q _flag_colours
        __cs_colours
        return 0
    end

    set -l snapshot ~/.local/state/claude/sessions.tsv

    if set -q _flag_restore; or set -q _flag_from
        set -l file $_flag_from
        set -q file[1]
        or set file (__cs_last_state)
        or begin
            echo 'cs: no history to reopen from' >&2
            return 1
        end
        __cs_restore $file $argv
        return
    end

    set -l parked (dirname $snapshot)/parked
    if set -q _flag_park
        __cs_park $parked $argv
        return
    else if set -q _flag_unpark
        __cs_unpark $parked $argv
        return
    else if set -q _flag_menu
        __cs_menu $snapshot $argv
        return
    end

    # Picking reads the snapshot the status bar keeps fresh, as claude-sessions is slow.
    set -l rows
    if set -q _flag_pick; and __cs_fresh $snapshot
        set rows (cat $snapshot)
    else
        set rows (claude-sessions)
    end
    set -l dead 0
    if not set -q rows[1]
        set -l last (__cs_last_state)
        or begin
            echo 'cs: no Claude sessions' >&2
            return 1
        end
        set rows (cat $last)
        set dead 1
        echo 'cs: nothing live — these were the last ones, `cs -r` reopens them' >&2
    end

    if set -q _flag_pick
        if set -q argv[1]
            set rows (__cs_match $argv[1] $rows)
            or return 1
        end
        set -l row (__cs_pick $rows)
        or return 1
        if test $dead -eq 1
            __cs_open $row
        else
            __cs_jump $row
        end
        return
    end

    if not set -q argv[1]
        __cs_list $rows
        return 0
    end

    # An exact window name wins outright; otherwise the freshest match does.
    set -l target
    for row in $rows
        if test (string split \t -- $row)[9] = "$argv[1]"
            set target $row
            break
        end
    end

    if not set -q target[1]
        set -l hits (__cs_match $argv[1] $rows)
        or return 1
        set target $hits[1]
        if set -q hits[2]
            echo "cs: "(count $hits)" matches, taking the freshest ("(string split \t -- $target)[9]")" >&2
        end
    end

    if test $dead -eq 1
        __cs_open $target
    else
        __cs_jump $target
    end
end

# Rows whose window, path or branch contain <name>, freshest first.
function __cs_match
    set -l name $argv[1]
    set -e argv[1]

    set -l hits
    for row in $argv
        set -l f (string split \t -- $row)
        string match -qi -- "*$name*" "$f[9] $f[2] $f[3]"
        and set -a hits $row
    end

    if not set -q hits[1]
        echo "cs: no session matching '$name'" >&2
        return 1
    end
    printf '%s\n' $hits | sort -t\t -k5,5rn
end

# status  SGR  label; the one table the listing and --colours share.
function __cs_palette
    printf '%s\n' \
        'working            32 working' \
        'background         96 background' \
        'idle               38;5;248 idle' \
        'waiting_input      93 waiting' \
        'waiting_permission 31 permission' \
        'error              31 error'
end

function __cs_colours
    echo 'cs status column'
    __cs_palette | awk '
        BEGIN { esc = sprintf("%c", 27); off = esc "[0m" }
        { printf "  %-19s %s%-12s%s SGR %s\n", $1, esc "[" $2 "m", $3, off, $2 }'
end

# Rows in, one coloured line each: window, then repo/worktree and branch as the
# Claude status line has them, then status and age. -s puts the tmux session
# ahead of the window. The palette and each pane's live cwd ride in ahead of
# the rows, awk -v not carrying the newlines they would otherwise need.
function __cs_format
    argparse s/session -- $argv
    or return 1
    set -l sess 0
    set -q _flag_session
    and set sess 1

    begin
        __cs_palette | awk '{print "C\t" $1 "\t" $2 "\t" $3}'
        tmux list-panes -a -F "W	#{pane_id}	#{@claude_cwd}	#{pane_title}" 2>/dev/null
        cat
    end | awk -F\t -v now=(date +%s) -v cols=$COLUMNS -v sess=$sess '
        function fit(s, n) {
            return length(s) > n ? substr(s, 1, n - 1) "…" : s
        }
        BEGIN {
            esc = sprintf("%c", 27); off = esc "[0m"
            dim = esc "[2m"; cyan = esc "[36m"; blue = esc "[34m"; red = esc "[31m"
            # COLUMNS is unset when fish is not interactive.
            room = (cols > 0 ? cols : 120) - 41 - (sess ? 11 : 0)
            if (room > 60) room = 60
            if (room < 20) room = 20
        }

        $1 == "C" { c[$2] = esc "[" $3 "m"; label[$2] = $4; next }
        $1 == "W" { live[$2] = $3; title[$2] = $4; next }

        {
            path = $2; branch = $3; state = $4; act = $5
            tsess = $6; widx = $8; wname = $9; pane = $10
            # Idle with shells left: background ones, as in the tmux marks.
            if (state == "idle" && $12 > 0) state = "background"

            # The live cwd follows Claude into a worktree; a recycled pane id
            # from another server would not sit under the same path.
            cwd = path
            if (pane in live && index(live[pane] "/", path "/") == 1) cwd = live[pane]

            wt = ""
            if (match(cwd, /\/\.worktrees\/[^\/]+/)) {
                wt = substr(cwd, RSTART + 12, RLENGTH - 12)
                cwd = substr(cwd, 1, RSTART - 1)
            }
            name = cwd; sub(/.*\//, "", name)
            if (wt != "") name = name "/" wt
            # The worktree is usually named after its branch, so it stands in.
            if (wt != "" || branch == "unknown") branch = ""

            plain = name (branch == "" ? "" : " git:(" branch ")")
            if (length(plain) > room) {
                if (branch != "" && room - length(name) - 7 >= 4)
                    branch = fit(branch, room - length(name) - 7)
                else {
                    branch = ""; name = fit(name, room)
                }
                plain = name (branch == "" ? "" : " git:(" branch ")")
            }
            repo = cyan name off (branch == "" ? "" : " " blue "git:(" red branch blue ")" off)

            # The task title of a live Claude pane, as in the tmux pickers, without its spinner.
            t = title[pane]
            if (pane in live && sub(/^[^A-Za-z0-9]+ /, "", t)) { text = fit(t, room) } else text = repo

            secs = now - act
            if (act == 0)          age = "-"
            else if (secs < 3600)  age = int(secs / 60) "m"
            else if (secs < 86400) age = int(secs / 3600) "h"
            else                   age = int(secs / 86400) "d"

            if (!(state in c)) c[state] = c["idle"]
            head = fit(wname, 26)

            printf "%s%s %s▪%s%" (26 - length(head)) "s %s%4s%s  %s\n",
                (sess ? dim sprintf("%-11s", fit(tsess ":" widx, 10)) off : dim sprintf("%-4s", widx) off),
                head, c[state], off, "", dim, age, off, text
        }'
end

# __cs_format, under a heading per tmux session once there is more than one.
function __cs_list
    set -l names (printf '%s\n' $argv | cut -f6 | awk '!seen[$0]++')
    if not set -q names[2]
        printf '%s\n' $argv | __cs_format
        return
    end

    for name in $names
        test "$name" = "$names[1]"
        or echo
        printf '\e[1m%s\e[0m\n' $name
        for row in $argv
            test (string split \t -- $row)[6] = "$name"
            and echo $row
        end | __cs_format
    end
end

# Freshest first, the tmux session ahead of each row once there is more than one.
function __cs_pick
    set -l rows (printf '%s\n' $argv | sort -t\t -k5,5rn)
    # Unset in fish -c, as in a tmux popup.
    set -q COLUMNS[1]; or set -lx COLUMNS (tput cols 2>/dev/null)
    set -l opt
    test (printf '%s\n' $rows | cut -f6 | sort -u | count) -gt 1
    and set opt -s

    set -l display (printf '%s\n' $rows | __cs_format $opt)
    set -l lines
    for i in (seq (count $rows))
        set -a lines (printf '%s\t%s\t%s' $i (string split \t -- $rows[$i])[10] $display[$i])
    end

    # The pane as it looks now, trailing blank lines dropped so follow lands on its last output.
    set -l sel (printf '%s\n' $lines \
        | fzf --delimiter=\t --with-nth=3 --ansi --prompt='claude> ' \
            --preview="tmux capture-pane -ep -t {2} 2>/dev/null | awk 'NF { n = NR } { l[NR] = \$0 } END { for (i = 1; i <= n; i++) print l[i] }'" \
            --preview-window=down,60%,follow)
    test -n "$sel"
    or return 1
    echo $rows[(string split \t -- $sel)[1]]
end

function __cs_jump
    set -l f (string split \t -- $argv[1])
    # One switch to the pane, so tmux's back history records where we came from.
    tmux switch-client -t $f[10]
end

# Backs `cs -r` and --from; sessions already running are left out.
function __cs_restore -d "Reopen the sessions in a snapshot file"
    set -l file $argv[1]
    set -e argv[1]

    set -l live
    for row in (claude-sessions)
        set -a live (string split \t -- $row)[1]
    end

    set -l rows
    for row in (cat $file)
        set -l f (string split \t -- $row)
        contains -- $f[1] $live
        and continue
        if set -q argv[1]
            string match -qi -- "*$argv[1]*" "$f[9] $f[2] $f[3]"
            or continue
        end
        set -a rows $row
    end

    if not set -q rows[1]
        echo "cs: nothing to reopen from $file"
        return 0
    end

    echo "from $file"
    __cs_list $rows
    read -l -P "reopen "(count $rows)" session(s)? [y/N] " reply
    or return 1
    string match -qr '^[yY]' -- $reply
    or return 1

    __cs_open $rows
end

# The previous server's last state in history/, see claude-sessions. Its final
# files may be a reboot stopping Claude, so among them and the newest one from
# before them, the one with the most sessions.
function __cs_last_state
    set -l dir ~/.local/state/claude/history
    set -l files $dir/*.tsv
    set -q files[1]
    or return 1

    set -l current
    set -l socket (tmux display-message -p '#{socket_path}' 2>/dev/null)
    and set current (stat -f %B $socket 2>/dev/null)
    set -l prev
    for born in (string replace -r -- '-.*' '' (path basename $files) | sort -un)
        test "$born" = "$current"
        or set prev $born
    end
    set -q prev[1]
    or return 1

    set -l mine $dir/$prev-*.tsv
    set -l end (stat -f %m $mine[-1])
    set -l picks
    for f in $mine
        if test (stat -f %m $f) -lt (math $end - 120)
            set picks $f
        else
            set -a picks $f
        end
    end

    set -l best
    set -l most 0
    for f in $picks
        set -l n (count < $f)
        if test $n -ge $most
            set best $f
            set most $n
        end
    end
    echo $best
end

# Each tmux session the snapshot recorded is reused if running, else recreated;
# one window per recorded window, one pane per Claude session in it.
function __cs_open
    # Grouped by tmux session, keeping the window and pane order within each.
    set -l rows (printf '%s\n' $argv | sort -s -t\t -k6,6)

    set -l names
    set -l prev ""
    set -l pane ""
    set -l opened 0

    for row in $rows
        set -l f (string split \t -- $row)

        if not test -d "$f[2]"
            echo "cs: $f[9] — $f[2] is gone, skipping" >&2
            continue
        end

        set -l spare
        if not contains -- $f[6] $names
            set -a names $f[6]
            if not tmux has-session -t "=$f[6]" 2>/dev/null
                tmux new-session -d -s $f[6]
                or return 1
                # The window a new session comes with is not one of ours.
                set spare (tmux display-message -p -t "=$f[6]:" '#{window_id}')
            end
        end

        if test "$f[7]" != "$prev"
            set pane (tmux new-window -t "=$f[6]:" -P -F '#{pane_id}' -n $f[9] -c $f[2])
            set prev $f[7]
        else
            set pane (tmux split-window -P -F '#{pane_id}' -t $pane -c $f[2])
            tmux select-layout -t $pane tiled >/dev/null
        end

        set -q spare[1]
        and tmux kill-window -t $spare

        # send-keys, not `claude` as the pane's command: quitting it would
        # otherwise take the pane down too.
        tmux send-keys -t $pane "claude --resume $f[1]" Enter
        set opened (math $opened + 1)
    end

    echo "reopened $opened session(s) in "(string join ', ' $names)

    if not set -q TMUX; and set -q names[1]
        tmux attach -t "=$names[1]"
    end
end

# Parked sessions are files named after the url-escaped tmux session, which
# keeps the name intact through tmux and fish quoting.
function __cs_park -a dir name
    test -n "$name"
    or set name (tmux display-message -p '#S')
    set name (string unescape --style=url -- $name)

    set -l rows
    for row in (claude-sessions)
        test (string split \t -- $row)[6] = "$name"
        and set -a rows $row
    end
    if not set -q rows[1]
        echo "cs: no Claude sessions in '$name'" >&2
        return 1
    end

    mkdir -p $dir
    and printf '%s\n' $rows >>$dir/(string escape --style=url -- $name).tsv
    and tmux kill-session -t "=$name"
end

# Reopens like `cs -r`, skipping sessions already live; switches [client] to it.
function __cs_unpark -a dir stem client
    set -l file $dir/$stem.tsv
    if not test -s $file
        echo "cs: nothing parked as '$stem'" >&2
        return 1
    end

    set -l live
    for row in (claude-sessions)
        set -a live (string split \t -- $row)[1]
    end
    set -l name (string split \t -- (head -n1 $file))[6]
    set -l rows
    for row in (cat $file)
        contains -- (string split \t -- $row)[1] $live
        or set -a rows $row
    end

    set -q rows[1]
    and __cs_open $rows >/dev/null
    rm -f $file

    test -n "$client"
    and tmux switch-client -c $client -t "=$name"
end

# display-menu: park the client's session, or unpark one, newest first.
function __cs_menu -a snapshot client
    set -l dir (dirname $snapshot)/parked
    set -l cur (tmux display-message -p -c $client '#S')
    set -l rows
    if __cs_fresh $snapshot
        set rows (awk -F\t -v s="$cur" '$6 == s' $snapshot)
    else
        set rows (claude-sessions | awk -F\t -v s="$cur" '$6 == s')
    end
    set -l stem (string escape --style=url -- $cur)

    set -l items
    if set -q rows[1]
        set -l busy (printf '%s\n' $rows | awk -F\t '$4 == "working"' | count)
        set -l note (count $rows)' claude'
        test $busy -gt 0
        and set note "$note, $busy working"
        set -a items "park $cur  #[dim]$note" p "run -b \"fish -c 'cs --park $stem'\""
    else
        set -a items "-park $cur  (no claude)" '' ''
    end
    set -a items '' '' ''

    set -l now (date +%s)
    set -l key 1
    set -l files $dir/*.tsv
    set -q files[1]
    and set files (ls -t $files)
    for file in $files
        set -l f (string split \t -- (head -n1 $file))
        set -l secs (math $now - (stat -f %m $file))
        set -l age (math -s0 $secs / 60)m
        test $secs -ge 3600; and set age (math -s0 $secs / 3600)h
        test $secs -ge 86400; and set age (math -s0 $secs / 86400)d
        set -l k ''
        test $key -le 9; and set k $key
        set -l s (path change-extension '' (path basename $file))
        set -a items "$f[6]  #[dim]$age, "(count < $file)" claude" "$k" \
            "run -b \"fish -c 'cs --unpark $s $client'\""
        set key (math $key + 1)
    end
    test $key -eq 1
    and set -a items '-nothing parked' '' ''

    tmux display-menu -c $client -x C -y C -T ' sessions ' $items
end

# Written by the status bar within the last half minute.
function __cs_fresh -a file
    test -e $file
    and test (math (date +%s) - (stat -f %m $file)) -lt 30
end
