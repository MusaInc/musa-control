# Preserve the user's interactive setup. OSC records are consumed from the
# raw pane by the gateway. tmux keeps them out of the visible screen.
[[ -r ~/.bashrc ]] && source ~/.bashrc
[[ -n ${MUSA_SHELL_HISTORY:-} ]] && HISTFILE=$MUSA_SHELL_HISTORY
history -c
[[ -r $HISTFILE ]] && history -r "$HISTFILE"

_musa_command_start() {
    local cmd
    cmd=$(HISTTIMEFORMAT= builtin history 1)
    [[ $cmd =~ ^[[:space:]]*([0-9]+)[[:space:]]+(.*)$ ]] || return
    [[ ${BASH_REMATCH[1]} != "${_musa_last_history:-}" ]] || return
    cmd=${BASH_REMATCH[2]}
    printf '\033]133;C;%s\t%s\007' "$PWD" "$cmd"
}
_musa_command_end() {
    local status=$?
    printf '\033]133;D;%d\007' "$status"
    local last
    last=$(HISTTIMEFORMAT= builtin history 1)
    [[ $last =~ ^[[:space:]]*([0-9]+) ]] && _musa_last_history=${BASH_REMATCH[1]}
    return "$status"
}
PS0+='$(_musa_command_start)'
PROMPT_COMMAND=(_musa_command_end "${PROMPT_COMMAND[@]}")
