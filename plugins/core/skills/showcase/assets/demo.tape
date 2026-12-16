# The README demo: `make demo` renders this to demo/demo.gif with VHS
# (https://github.com/charmbracelet/vhs). Show the result, not the install:
# two or three commands, each with a one-line `# comment` typed first.
# It must run offline, with no secrets, on ubuntu-latest.
Output demo/demo.gif
Require {{name}}
Set Shell bash
Set FontSize 15
Set Width 1240
Set Height 760
Set Padding 20
Set Theme "Catppuccin Mocha"
Set TypingSpeed 45ms

Hide
Type "cd demo && export PS1='$ ' && clear"
Enter
Show

Type "# TODO: one line on what this shows"
Enter
Type "{{name}} --help"
Sleep 400ms
Enter
Sleep 4s
