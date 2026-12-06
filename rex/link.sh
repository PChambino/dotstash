#!/bin/sh
set -e
cd `dirname $0`
. ../scripts/link_file.sh

mkdir -p ~/.config/rex
link_file `pwd`/init.lua ~/.config/rex/init.lua
