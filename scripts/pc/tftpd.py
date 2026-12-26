import os, socket, struct, sys, threading, time

ROOT = r"C:\temp\tftp"
LOG = r"C:\temp\tftpd.log"

def log(msg):
    with open(LOG, "a", encoding="utf-8") as f:
        f.write("%s %s\n" % (time.strftime("%H:%M:%S"), msg))

def build_data(block, payload):
    return struct.pack("!HH", 3, block) + payload

def build_error(code, msg):
    return struct.pack("!HH", 5, code) + msg.encode() + b"\x00"

def serve(addr, filename, opts):
    try:
        path = os.path.join(ROOT, os.path.basename(filename))
        with open(path, "rb") as f:
            data = f.read()
    except Exception as e:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.sendto(build_error(1, "not found"), addr)
        s.close()
        log("ERR open %s: %s" % (filename, e))
        return

    blksize = 512
    if opts.get(b"blksize"):
        try:
            blksize = max(8, min(1468, int(opts[b"blksize"])))
        except Exception:
            blksize = 512

    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(("", 0))
    s.settimeout(3.0)

    log("SEND %s size=%d blksize=%d to %s:%d" % (filename, len(data), blksize, addr[0], addr[1]))

    if opts:
        oack = struct.pack("!H", 6)
        for k, v in opts.items():
            oack += k + b"\x00" + v + b"\x00"
        s.sendto(oack, addr)
        try:
            pkt, peer = s.recvfrom(2048)
        except socket.timeout:
            log("timeout waiting OACK ack")
            s.close()
            return
    else:
        peer = addr

    nblocks = len(data) // blksize + 1
    block = 1
    off = 0
    retries = 0
    while True:
        payload = data[off:off + blksize]
        s.sendto(build_data(block, payload), peer)
        try:
            pkt, peer = s.recvfrom(2048)
        except socket.timeout:
            retries += 1
            if retries > 6:
                log("too many timeouts at block %d" % block)
                s.close()
                return
            continue
        if len(pkt) < 4:
            continue
        op = struct.unpack("!H", pkt[:2])[0]
        if op == 5:
            log("peer error: %r" % pkt[4:])
            s.close()
            return
        if op != 4:
            continue
        ack = struct.unpack("!H", pkt[2:4])[0]
        if ack != (block & 0xFFFF):
            continue
        retries = 0
        off += len(payload)
        if len(payload) < blksize:
            log("DONE %s blocks=%d" % (filename, block))
            s.close()
            return
        block += 1
        if block > 0xFFFF:
            block = 0

def main():
    open(LOG, "w").close()
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("0.0.0.0", 69))
    log("tftp server listening on 0.0.0.0:69 root=%s" % ROOT)
    while True:
        try:
            pkt, addr = sock.recvfrom(2048)
        except Exception as e:
            log("recv err %s" % e)
            continue
        if len(pkt) < 4:
            continue
        op = struct.unpack("!H", pkt[:2])[0]
        if op != 1:
            continue
        parts = pkt[2:].split(b"\x00")
        filename = parts[0].decode(errors="replace")
        opts = {}
        rest = [p for p in parts[2:] if p]
        for i in range(0, len(rest) - 1, 2):
            opts[rest[i].lower()] = rest[i + 1]
        log("RRQ %s opts=%r from %s:%d" % (filename, opts, addr[0], addr[1]))
        threading.Thread(target=serve, args=(addr, filename, opts), daemon=True).start()

if __name__ == "__main__":
    main()
