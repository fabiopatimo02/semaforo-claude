-- Riavvia il Semaforo di Claude (e la barra degli export di Final Cut, quando c'è).
set casa to POSIX path of (path to home folder)
do shell script "pkill -f 'Semaforo Claude.app/Contents/MacOS/Semaforo'; sleep 0.7; open " & quoted form of (casa & "Applications/Semaforo Claude.app") & "; true"
do shell script "test -d " & quoted form of (casa & "Applications/Export Final Cut.app") & " && open " & quoted form of (casa & "Applications/Export Final Cut.app") & "; true"
display notification "Semaforo e barre di Claude riavviati" with title "Barre di Claude"
