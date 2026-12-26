"""Exercise a long-lived agent client using the release binary."""

import json
import select
import subprocess
import sys


def exercise(p):
    def request(obj):
        data = obj if isinstance(obj, bytes) else json.dumps(obj).encode("utf-8")
        p.stdin.write(data + b"\n")
        p.stdin.flush()
        if not select.select([p.stdout], [], [], 3)[0]:
            raise TimeoutError("no response while stdin was open")
        return json.loads(p.stdout.readline())

    initial = request({"op": "feed", "text": "ICHOR\r\nRun   0%"})
    frame = request({"op": "frame"})
    assert frame["base"] == 0 and frame["revision"] == initial["revision"]
    assert [row["text"] for row in frame["lines"]] == ["ICHOR", "Run   0%", ""]
    update = request({"op": "feed", "text": "\r\x1b[32mRun 100%\x1b[0m"})
    delta = request({"op": "frame", "since": initial["revision"]})
    assert delta["base"] == initial["revision"]
    assert delta["lines"] == [{"y": 1, "text": "Run 100%"}]
    assert request({"op": "cell", "x": 0, "y": 1})["fg"] == 0x01000002
    for invalid in (b"{", b"\xff", b"x" * 65537, {"op": "resize", "cols": 0, "rows": 1},
                    {"op": "cell", "x": 40}, {"op": "unknown"}):
        assert "error" in request(invalid)
    assert request({"op": "frame", "since": update["revision"]})["lines"] == []
    request({"op": "feed", "text": "\r\nNeky\r\nПривет!"})
    assert request({"op": "history", "y": 0})["text"] == "ICHOR"
    request({"op": "resize", "cols": 18, "rows": 2})
    assert request({"op": "line", "y": 1})["text"] == "Привет!"
    assert request({"op": "frame", "since": update["revision"]})["base"] == 0
    request({"op": "feed", "text": "\r👩🏽‍💻ạ́"})
    assert request({"op": "cluster", "y": 1})["text"] == "👩🏽‍💻"
    assert request({"op": "cluster", "x": 1, "y": 1})["text"] == ""
    assert request({"op": "cluster", "x": 2, "y": 1})["text"] == "ạ́"
    assert request({"op": "cluster", "x": 18}) == {"error": "outside_buffer"}


def main():
    p = subprocess.Popen([sys.argv[1], "--cols", "20", "--rows", "3", "--session"],
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    try:
        exercise(p)
        p.stdin.close()
        assert p.wait(timeout=3) == 0
    finally:
        if p.poll() is None:
            p.kill()
            p.wait()
        p.stdout.close()
    print("PASS: live frame, row delta, cell style, invalid requests, history and resize")


if __name__ == "__main__":
    main()
