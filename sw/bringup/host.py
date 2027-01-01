#!/usr/bin/env python3
"""Shows what bringup.c prints, saves it, and measures our core's real clock from the time the speed test takes.

  host.py <serial port> [log file]        needs pyserial; the port is a USB serial adapter on the board's header J4
A speed is right only if the measured clock agrees: a clock generator that has not locked runs at another speed.
"""
import re, sys, time

def clock(start, end, cycles):
    return cycles / (end - start) / 1e6

def main():
    import serial
    log = open(sys.argv[2] if len(sys.argv) > 2 else "bringup.log", "a")
    start = None
    with serial.Serial(sys.argv[1], 9600, timeout=None) as s:
        while True:
            # the end of a run is its line's first byte: the rest takes about 1ms a character
            first = s.read(1); t = time.monotonic()
            line = (first + s.readline()).decode(errors="replace").rstrip()
            t_end = time.monotonic()
            m = re.match(r"SPEED (\d+)MHz (start|end)", line)
            if m and m[2] == "start": start = t_end
            elif m and start and (c := re.search(r"cycles (\d+)", line)):
                line += f"   [measured {clock(start, t, int(c[1])):.1f}MHz]"; start = None
            out = f"{time.strftime('%H:%M:%S')} {line}"
            print(out, flush=True); log.write(out + "\n"); log.flush()

if __name__ == "__main__":
    main()
