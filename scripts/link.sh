#!/bin/sh
set -e
cd `dirname $0`
. ./link_file.sh

mkdir -p ~/.local/bin
link_file `pwd`/wt-list ~/.local/bin/wt-list
link_file `pwd`/wt-preview ~/.local/bin/wt-preview
link_file `pwd`/claude-sessions ~/.local/bin/claude-sessions
link_file `pwd`/claude-notify ~/.local/bin/claude-notify
link_file `pwd`/claude-statusline ~/.local/bin/claude-statusline
link_file `pwd`/claude-usage ~/.local/bin/claude-usage
link_file `pwd`/tmux-claude-status ~/.local/bin/tmux-claude-status
link_file `pwd`/tmux-claude-cwd ~/.local/bin/tmux-claude-cwd
link_file `pwd`/imgcat ~/.local/bin/imgcat
link_file `pwd`/dia ~/.local/bin/dia
link_file `pwd`/dia-cdp ~/.local/bin/dia-cdp
