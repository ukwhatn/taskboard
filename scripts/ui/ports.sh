# 確かめ方のスクリプトが使う口の番号（source して使う）。並べて回した確かめ方どうしが同じ番号の口を取り合うと、
# 後から起こした一時の daemon やアプリが listen できず、先に動いていた別の確かめ方の daemon に繋いで unauthorized で落ちるので、
# 既定の番号が使われていれば空いている番号を選ぶ。
#
#   free_port 5822   → 5822 が空いていれば 5822、使われていれば OS が選んだ空いている番号
free_port() {
    python3 -I -c '
import socket, sys
def bindable(port):
    with socket.socket() as s:
        try:
            s.bind(("127.0.0.1", port))
            return True
        except OSError:
            return False
want = int(sys.argv[1])
if bindable(want):
    print(want)
else:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        print(s.getsockname()[1])
' "$1"
}
