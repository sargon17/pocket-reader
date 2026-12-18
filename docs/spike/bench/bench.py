#!/usr/bin/env python3
"""Benchmark a Pocket TTS HTTP server (Python `pocket-tts serve` or PocketTTS.cpp `--server`).

Standard library only. For each run it:
  1. starts the server, and times launch -> first 200 from GET /health  (cold start)
  2. samples the RSS of the server process tree every 50 ms              (peak RAM)
  3. POSTs each text to /tts once and times the first audio byte and the
     whole response                                                       (TTFA, RTF)
  4. stops the server.

Usage:
  bench.py --engine python --label py --port 8791 --runs 3 -- <server command ...>
  bench.py --engine cpp    --label cpp-int8 --port 8792 --runs 3 -- <server command ...>
Results go to results.jsonl next to this script (one JSON line per request).
"""
import argparse, http.client, json, os, signal, statistics, struct, subprocess, sys, threading, time, uuid, wave

HERE = os.path.dirname(os.path.abspath(__file__))
TEXTS = ["short", "paragraph", "five"]
SR = 24_000
CPP_VOICE = "michael.wav"


def rss_tree_kb(root):
    out = subprocess.run(["ps", "-A", "-o", "pid=,ppid=,rss="], capture_output=True, text=True).stdout
    procs = [tuple(map(int, l.split())) for l in out.splitlines() if l.strip()]
    kids, rss = {}, {}
    for pid, ppid, r in procs:
        kids.setdefault(ppid, []).append(pid)
        rss[pid] = r
    total, stack = 0, [root]
    while stack:
        p = stack.pop()
        total += rss.get(p, 0)
        stack += kids.get(p, [])
    return total


class Sampler(threading.Thread):
    def __init__(self, pid):
        super().__init__(daemon=True)
        self.pid, self.peak, self.stop = pid, 0, False

    def run(self):
        while not self.stop:
            self.peak = max(self.peak, rss_tree_kb(self.pid))
            time.sleep(0.05)


def health(port):
    try:
        c = http.client.HTTPConnection("127.0.0.1", port, timeout=1)
        c.request("GET", "/health")
        return c.getresponse().status == 200
    except OSError:
        return False


def request(engine, port, text):
    """Returns (ttfa_s, total_s, audio_s, pcm_float_list)."""
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=600)
    if engine == "python":
        b = "b" + uuid.uuid4().hex
        body = "".join(f'--{b}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'
                       for k, v in [("text", text), ("voice_url", "michael")]) + f"--{b}--\r\n"
        headers = {"Content-Type": f"multipart/form-data; boundary={b}"}
        body = body.encode()
    else:
        body = json.dumps({"text": text, "voice": CPP_VOICE}).encode()
        headers = {"Content-Type": "application/json"}
    t0 = time.perf_counter()
    c.request("POST", "/tts", body=body, headers=headers)
    r = c.getresponse()
    if r.status != 200:
        raise RuntimeError(f"HTTP {r.status}: {r.read()[:200]}")
    buf, ttfa, header_done, data_start = bytearray(), None, engine != "python", 0
    while True:
        chunk = r.read1(65536)
        if not chunk:
            break
        buf += chunk
        if not header_done:
            ds = wav_data_start(buf)
            if ds is not None:
                header_done, data_start = True, ds
        if header_done and ttfa is None and len(buf) > data_start:
            ttfa = time.perf_counter() - t0
    total = time.perf_counter() - t0
    pcm = bytes(buf[data_start:])
    if engine == "python":
        n = len(pcm) // 2
        samples = [s / 32768 for s in struct.unpack(f"<{n}h", pcm[: n * 2])]
    else:
        n = len(pcm) // 4
        samples = list(struct.unpack(f"<{n}f", pcm[: n * 4]))
    return ttfa, total, n / SR, samples


def wav_data_start(h):
    if len(h) < 12:
        return None
    i = 12
    while i + 8 <= len(h):
        cid, size = h[i:i + 4], struct.unpack("<I", h[i + 4:i + 8])[0]
        if cid == b"data":
            return i + 8
        i += 8 + size
    return None


def save_wav(path, samples):
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
        w.writeframes(b"".join(struct.pack("<h", max(-32768, min(32767, int(s * 32767)))) for s in samples))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--engine", choices=["python", "cpp"], required=True)
    ap.add_argument("--label", required=True)
    ap.add_argument("--port", type=int, required=True)
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--cwd", default=None)
    ap.add_argument("--wav", default=None, help="save the paragraph from run 1 here")
    ap.add_argument("--cpp-voice", default="michael.wav", help="voice name sent to the C++ /tts")
    ap.add_argument("cmd", nargs=argparse.REMAINDER)
    a = ap.parse_args()
    global CPP_VOICE
    CPP_VOICE = a.cpp_voice
    cmd = a.cmd[1:] if a.cmd and a.cmd[0] == "--" else a.cmd
    texts = {t: open(os.path.join(HERE, f"{t}.txt")).read().strip() for t in TEXTS}
    if health(a.port):
        sys.exit(f"port {a.port} already in use")
    out = open(os.path.join(HERE, "results.jsonl"), "a")
    for run in range(1, a.runs + 1):
        log = open(os.path.join(HERE, f"server-{a.label}.log"), "a")
        t0 = time.perf_counter()
        p = subprocess.Popen(cmd, cwd=a.cwd, stdout=log, stderr=log, start_new_session=True)
        sampler = Sampler(p.pid); sampler.start()
        while not health(a.port):
            if p.poll() is not None:
                sys.exit(f"server exited with {p.returncode}, see server-{a.label}.log")
            time.sleep(0.02)
        cold = time.perf_counter() - t0
        rec = {"label": a.label, "run": run, "cold_start_s": round(cold, 3)}
        print(json.dumps(rec), flush=True); out.write(json.dumps(rec) + "\n")
        for i, t in enumerate(TEXTS):
            ttfa, total, audio, samples = request(a.engine, a.port, texts[t])
            rec = {"label": a.label, "run": run, "text": t, "first_request": i == 0,
                   "ttfa_s": round(ttfa, 3), "total_s": round(total, 3), "audio_s": round(audio, 2),
                   "rtf_x": round(audio / total, 2), "peak_rss_mb": round(sampler.peak / 1024)}
            print(json.dumps(rec), flush=True); out.write(json.dumps(rec) + "\n")
            if run == 1 and t == "paragraph" and a.wav:
                save_wav(a.wav, samples)
        sampler.stop = True; sampler.join()
        rec = {"label": a.label, "run": run, "peak_rss_mb": round(sampler.peak / 1024)}
        print(json.dumps(rec), flush=True); out.write(json.dumps(rec) + "\n")
        os.killpg(p.pid, signal.SIGTERM)
        try:
            p.wait(10)
        except subprocess.TimeoutExpired:
            os.killpg(p.pid, signal.SIGKILL); p.wait()
        log.close()
        time.sleep(1)
    out.close()


if __name__ == "__main__":
    main()
