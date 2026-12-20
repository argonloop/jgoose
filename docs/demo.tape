# Records docs/demo.gif with vhs (https://github.com/charmbracelet/vhs).
# Run from repo root: scripts/demo.sh   (starts an offline fake provider, then vhs docs/demo.tape)
Output docs/demo.gif
Require jgoose
Set Shell "bash"
Set FontSize 16
Set Width 1200
Set Height 640
Set Padding 16
Set Theme "Catppuccin Mocha"
Set TypingSpeed 45ms

Hide
Type "cd $DEMO_DIR && clear" Enter
Show
Type "jgoose" Sleep 300ms Enter
Sleep 1.5s
Type "please WRITE a hello file" Sleep 400ms Enter
Sleep 2s
Enter
Sleep 2.5s
Type "/quit" Sleep 300ms Enter
Sleep 800ms
Type "cat out.txt" Sleep 300ms Enter
Sleep 2s
