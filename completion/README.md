# completion

Shell completion shims. Both only call `mp __complete <words>...` (`cmd/complete.sh`) on the `mp` found on `PATH`
and print its candidates; they hold no option lists of their own.

| File | Shell |
|---|---|
| `mp.bash` | bash, linked by `install.sh` into the bash-completion user directory |
| `_mp` | zsh, added through `fpath` |
