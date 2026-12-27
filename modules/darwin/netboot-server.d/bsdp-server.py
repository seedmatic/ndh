#!/usr/bin/env python3
import socket
import struct

SERVER_IP = "@serverIp@"
BOOTFILE = "@bootfile@"
IPXE_BOOT_URL = "@ipxeBootUrl@"
IMAGE_ID = 0x81000001
IMAGE_NAME = "NetBoot"
IP_POOL_START = @ipPoolStart@
IP_POOL_END = @ipPoolEnd@
STATIC_LEASES = @staticLeases@
leases = {}

def ip_str(n):
    return "@subnetPrefix@." + str(n)

def build_bsdp_list():
    msg_type = bytes([1, 1, 1])
    version = bytes([2, 2, 0x01, 0x01])
    ip = socket.inet_aton(SERVER_IP)
    server_id = bytes([3, 4]) + ip
    priority = bytes([4, 2]) + struct.pack("!H", 32768)
    default_img = bytes([7, 4]) + struct.pack("!I", IMAGE_ID)
    name = IMAGE_NAME.encode("ascii")
    img_list = bytes([9, 4 + 1 + len(name)]) + struct.pack("!I", IMAGE_ID) + bytes([len(name)]) + name
    return msg_type + version + server_id + priority + default_img + img_list

def build_bsdp_select_ack():
    msg_type = bytes([1, 1, 2])
    version = bytes([2, 2, 0x01, 0x01])
    ip = socket.inet_aton(SERVER_IP)
    server_id = bytes([3, 4]) + ip
    selected_img = bytes([8, 4]) + struct.pack("!I", IMAGE_ID)
    return msg_type + version + server_id + selected_img

def parse_options(data, offset):
    opts = {}
    i = offset
    while i < len(data):
        t = data[i]
        if t == 255:
            break
        if t == 0:
            i += 1
            continue
        if i + 1 >= len(data):
            break
        ln = data[i + 1]
        if i + 2 + ln > len(data):
            break
        val = data[i + 2:i + 2 + ln]
        if t not in opts:
            opts[t] = val
        i += 2 + ln
    return opts

def get_bsdp_msg_type(opt43):
    i = 0
    while i < len(opt43):
        if i + 1 >= len(opt43):
            break
        sub = opt43[i]
        ln = opt43[i + 1]
        if i + 2 + ln > len(opt43):
            break
        val = opt43[i + 2:i + 2 + ln]
        if sub == 1 and val:
            return val[0]
        i += 2 + ln
    return None

def allocate_ip(mac):
    if mac in STATIC_LEASES:
        leases[STATIC_LEASES[mac]] = mac
        return STATIC_LEASES[mac]
    for n in range(IP_POOL_START, IP_POOL_END + 1):
        ip = "@subnetPrefix@." + str(n)
        if ip in STATIC_LEASES.values():
            continue
        if ip not in leases or leases[ip] == mac:
            leases[ip] = mac
            return ip
    return None

def is_ipxe_client(options):
    # iPXE announces itself with user class "iPXE" (77) and its feature option (175); firmware PXE
    # (Apple BSDP, OVMF) sends neither and must keep the TFTP bootfile.
    return options.get(77) == b"iPXE" or 175 in options

def build_offer(xid, ciaddr, chaddr, yiaddr_ip, is_ipxe=False):
    op = 2; htype = 1; hlen = 6; hops = 0
    secs = 0; flags = 0
    yiaddr = struct.unpack("!I", socket.inet_aton(yiaddr_ip))[0]
    siaddr = struct.unpack("!I", socket.inet_aton(SERVER_IP))[0]
    giaddr = 0
    chaddr_padded = chaddr + b'\x00' * (16 - len(chaddr))
    sname = b"@serverName@" + b'\x00' * (64 - @serverNameLen@)
    _bf = IPXE_BOOT_URL if is_ipxe else BOOTFILE
    file_name = _bf.encode() + b'\x00' * (128 - len(_bf))
    pkt = struct.pack("!BBBB IHHIIII 16s 64s 128s".replace(" ", ""),
        op, htype, hlen, hops, xid, secs, flags,
        ciaddr, yiaddr, siaddr, giaddr,
        chaddr_padded, sname, file_name)
    pkt += b'\x63\x82\x53\x63'
    opts = bytearray()
    opts += bytes([53, 1, 2])
    opts += bytes([54, 4]) + socket.inet_aton(SERVER_IP)
    opts += bytes([51, 4]) + struct.pack("!I", @leaseTime@)
    opts += bytes([1, 4]) + socket.inet_aton("255.255.255.0")
    opts += bytes([28, 4]) + socket.inet_aton("@subnetPrefix@.255")
    bsdp = build_bsdp_list()
    opts += bytes([43, len(bsdp)]) + bsdp
    vc = b"AAPLBSDPC"
    opts += bytes([60, len(vc)]) + vc
    opts += bytes([66, len(SERVER_IP)]) + SERVER_IP.encode()
    bootfile_opt = IPXE_BOOT_URL if is_ipxe else BOOTFILE
    opts += bytes([67, len(bootfile_opt)]) + bootfile_opt.encode()
    opts += bytes([255])
    pkt += bytes(opts)
    if len(pkt) < 300:
        pkt += b'\x00' * (300 - len(pkt))
    return pkt

def build_ack(xid, ciaddr, chaddr, yiaddr_ip, bsdp_type, is_ipxe=False):
    op = 2; htype = 1; hlen = 6; hops = 0
    secs = 0; flags = 0
    yiaddr = struct.unpack("!I", socket.inet_aton(yiaddr_ip))[0]
    siaddr = struct.unpack("!I", socket.inet_aton(SERVER_IP))[0]
    giaddr = 0
    chaddr_padded = chaddr + b'\x00' * (16 - len(chaddr))
    sname = b"@serverName@" + b'\x00' * (64 - @serverNameLen@)
    _bf = IPXE_BOOT_URL if is_ipxe else BOOTFILE
    file_name = _bf.encode() + b'\x00' * (128 - len(_bf))
    pkt = struct.pack("!BBBB IHHIIII 16s 64s 128s".replace(" ", ""),
        op, htype, hlen, hops, xid, secs, flags,
        ciaddr, yiaddr, siaddr, giaddr,
        chaddr_padded, sname, file_name)
    pkt += b'\x63\x82\x53\x63'
    opts = bytearray()
    opts += bytes([53, 1, 5])
    opts += bytes([54, 4]) + socket.inet_aton(SERVER_IP)
    opts += bytes([51, 4]) + struct.pack("!I", @leaseTime@)
    opts += bytes([1, 4]) + socket.inet_aton("255.255.255.0")
    opts += bytes([28, 4]) + socket.inet_aton("@subnetPrefix@.255")
    if bsdp_type == 1:
        bsdp = build_bsdp_list()
    else:
        bsdp = build_bsdp_select_ack()
    opts += bytes([43, len(bsdp)]) + bsdp
    vc = b"AAPLBSDPC"
    opts += bytes([60, len(vc)]) + vc
    opts += bytes([66, len(SERVER_IP)]) + SERVER_IP.encode()
    bootfile_opt = IPXE_BOOT_URL if is_ipxe else BOOTFILE
    opts += bytes([67, len(bootfile_opt)]) + bootfile_opt.encode()
    opts += bytes([255])
    pkt += bytes(opts)
    if len(pkt) < 300:
        pkt += b'\x00' * (300 - len(pkt))
    return pkt

# struct in_pktinfo {ipi_ifindex; ipi_spec_dst; ipi_addr}. macOS sends a limited broadcast out of the
# default route's interface unless the index is set, so each reply leaves by the request's interface.
PKTINFO = struct.Struct("=I4s4s")
RECVPKTINFO = getattr(socket, "IP_RECVPKTINFO", socket.IP_PKTINFO)

def arrival_ifindex(ancdata):
    for level, kind, data in ancdata:
        if level == socket.IPPROTO_IP and kind == socket.IP_PKTINFO:
            return PKTINFO.unpack(data[:PKTINFO.size])[0]
    return 0

def send_reply(sock, packet, destination, ifindex):
    # Keep UDP 67 while selecting the private address on this multihomed Mac.
    pktinfo = PKTINFO.pack(ifindex, socket.inet_aton(SERVER_IP), b"\x00" * 4)
    sock.sendmsg(
        [packet],
        [(socket.IPPROTO_IP, socket.IP_PKTINFO, pktinfo)],
        0,
        (destination, 68),
    )

def main():
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
    except Exception:
        pass
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    sock.setsockopt(socket.IPPROTO_IP, RECVPKTINFO, 1)
    sock.bind(("0.0.0.0", 67))
    print("BSDP+DHCP server listening on UDP 67 (@subnetPrefix@.0/24)", flush=True)
    while True:
        try:
            data, ancdata, _, addr = sock.recvmsg(4096, socket.CMSG_SPACE(PKTINFO.size))
            ifindex = arrival_ifindex(ancdata)
            if len(data) < 240:
                continue
            op = data[0]
            if op != 1:
                continue
            xid = struct.unpack("!I", data[4:8])[0]
            ciaddr = struct.unpack("!I", data[12:16])[0]
            chaddr = data[28:34]
            magic = data[236:240]
            if magic != b'\x63\x82\x53\x63':
                continue
            options = parse_options(data, 240)
            msg_type = options.get(53, b'\x00')[0] if 53 in options else 0
            mac = ":".join(f"{b:02x}" for b in chaddr)
            if chaddr != bytes.fromhex("@clientMac@"):
                continue
            ciaddr_str = socket.inet_ntoa(struct.pack("!I", ciaddr)) if ciaddr != 0 else "0.0.0.0"
            bsdp_mt = get_bsdp_msg_type(options.get(43, b''))
            is_ipxe = is_ipxe_client(options)
            print(f"{'DISCOVER' if msg_type == 1 else 'INFORM' if msg_type == 8 else 'MSG' + str(msg_type)} from {mac} ({ciaddr_str}), BSDP mt={bsdp_mt}, ipxe={is_ipxe}", flush=True)
            if msg_type == 1:
                ip = allocate_ip(mac)
                if not ip:
                    print("  -> No IP available", flush=True)
                    continue
                resp = build_offer(xid, 0, chaddr, ip, is_ipxe)
                send_reply(sock, resp, "255.255.255.255", ifindex)
                print(f"  -> OFFER (IP={ip}, BSDP LIST, ipxe={is_ipxe}) to broadcast:68", flush=True)
            elif msg_type == 3:
                ip = None
                for k, v in leases.items():
                    if v == mac:
                        ip = k
                        break
                if not ip:
                    ip = allocate_ip(mac)
                if not ip:
                    print("  -> No IP available", flush=True)
                    continue
                resp = build_ack(xid, 0, chaddr, ip, 1, is_ipxe)
                send_reply(sock, resp, "255.255.255.255", ifindex)
                print(f"  -> ACK (IP={ip}, ipxe={is_ipxe}) to broadcast:68", flush=True)
            elif msg_type == 8:
                if bsdp_mt == 2:
                    bsdp_resp = 2
                else:
                    bsdp_resp = 1
                ip = ciaddr_str if ciaddr != 0 else allocate_ip(mac)
                if not ip:
                    print("  -> No IP available", flush=True)
                    continue
                resp = build_ack(xid, ciaddr, chaddr, ip, bsdp_resp, is_ipxe)
                if ciaddr != 0:
                    send_reply(sock, resp, ciaddr_str, ifindex)
                    print(f"  -> ACK ({'LIST' if bsdp_resp == 1 else 'SELECT/ACK'}) to {ciaddr_str}:68", flush=True)
                else:
                    send_reply(sock, resp, "255.255.255.255", ifindex)
                    print(f"  -> ACK ({'LIST' if bsdp_resp == 1 else 'SELECT/ACK'}) to broadcast:68", flush=True)
            else:
                continue
        except Exception as e:
            print(f"Error: {e}", flush=True)

if __name__ == '__main__':
    main()
