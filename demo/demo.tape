# The README demo: `make demo` renders this to demo/demo.gif. It runs the
# showcase skill's script on a throwaway repo; nothing leaves the machine.
Output demo/demo.gif
Require git
Set Shell bash
Set FontSize 15
Set Width 1400
Set Height 470
Set Padding 20
Set Theme "Catppuccin Mocha"
Set TypingSpeed 40ms

Hide
Type `A="$PWD"; showcase() { python3 "$A/plugins/core/skills/showcase/scripts/audit_showcase.py" "$@"; }; d=$(mktemp -d)/acme-cli; mkdir -p "$d" && cd "$d" && git init -q && printf '# acme-cli\n' > README.md && export PS1='$ ' && clear`
Enter
Show

Type "# A new public repo. What does a stranger (or an AI tool) see?"
Enter
Type "showcase audit --repo-path . | head -16"
Sleep 300ms
Enter
Sleep 4.5s

Hide
Type "clear"
Enter
Show
Type "# Scaffold the missing files, plus a demo GIF re-recorded on every release:"
Enter
Type "showcase scaffold --repo-path . --repo acme/acme-cli --demo vhs"
Sleep 300ms
Enter
Sleep 5s

Hide
Type "clear"
Enter
Show
Type "# What is left is listed, not guessed:"
Enter
Type "showcase audit --repo-path . | grep -E 'GAP|demo' | head -14"
Sleep 300ms
Enter
Sleep 5s
