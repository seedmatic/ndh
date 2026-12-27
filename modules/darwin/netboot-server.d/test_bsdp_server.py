import contextlib
import io
from pathlib import Path
import socket
import struct
import unittest
from unittest.mock import patch


class StopServer(BaseException):
    pass


class ReplyPortTest(unittest.TestCase):
    def setUp(self):
        source = Path(__file__).with_name("bsdp-server.py").read_text()
        substitutions = {
            "serverIp": "127.0.0.1",
            "bootfile": "nixos-netboot.efi",
            "subnetPrefix": "127.0.0",
            "ipPoolStart": "10",
            "ipPoolEnd": "20",
            "leaseTime": "120",
            "serverName": "bioskop",
            "serverNameLen": "7",
            "clientMac": "020000000042",
            "staticLeases": '{"02:00:00:00:00:42": "127.0.0.15"}',
        }
        for name, value in substitutions.items():
            source = source.replace(f"@{name}@", value)
        self.server = {"__name__": "bsdp_test"}
        exec(compile(source, "bsdp-server.py", "exec"), self.server)

    def test_replies_use_the_listening_port(self):
        server = self.server
        real_socket = socket.socket
        cases = [(1, "0.0.0.0"), (3, "0.0.0.0"),
                 (8, "0.0.0.0"), (8, "127.0.0.10")]
        for message_type, client_ip in cases:
            with self.subTest(message_type=message_type, client_ip=client_ip):
                request = bytearray(240)
                request[:3] = bytes([1, 1, 6])
                request[4:8] = struct.pack("!I", 1234)
                request[12:16] = socket.inet_aton(client_ip)
                request[28:34] = bytes.fromhex("020000000042")
                request[236:240] = b"\x63\x82\x53\x63"
                request += bytes([53, 1, message_type, 43, 3, 1, 1, 1, 255])

                with contextlib.ExitStack() as stack:
                    receiver = stack.enter_context(real_socket(socket.AF_INET, socket.SOCK_DGRAM))
                    receiver.bind(("127.0.0.1", 0))
                    receiver.settimeout(1)
                    sockets = []

                    class TestSocket:
                        def __init__(self, *args):
                            self.socket = stack.enter_context(real_socket(*args))
                            sockets.append(self.socket)
                            self.received = False

                        def setsockopt(self, *args):
                            self.socket.setsockopt(*args)

                        def bind(self, address):
                            self.socket.bind(("0.0.0.0", 0))

                        def recvmsg(self, size, ancsize):
                            if self.received:
                                raise StopServer()
                            self.received = True
                            return bytes(request), [], 0, ("127.0.0.1", 68)

                        def sendto(self, data, address):
                            return self.socket.sendto(data, receiver.getsockname())

                        def sendmsg(self, buffers, ancillary, flags, address):
                            return self.socket.sendmsg(
                                buffers, ancillary, flags, receiver.getsockname()
                            )

                        def close(self):
                            self.socket.close()

                    with patch.object(socket, "socket", TestSocket):
                        with contextlib.redirect_stdout(io.StringIO()):
                            with self.assertRaises(StopServer):
                                server["main"]()
                    reply, sender = receiver.recvfrom(4096)
                    self.assertEqual(sender[1], sockets[0].getsockname()[1])
                    self.assertEqual(sender[0], "127.0.0.1")
                    self.assertEqual(reply[4:8], request[4:8])

    def test_list_advertises_images_in_the_boot_image_list_option(self):
        reply = self.server["build_ack"](
            1234, 0, bytes.fromhex("020000000042"), "0.0.0.0", 1
        )
        options = self.server["parse_options"](reply, 240)
        bsdp = self.server["parse_options"](options[43], 0)
        self.assertIn(9, bsdp)
        self.assertEqual(bsdp[9], b"\x81\x00\x00\x01\x07NetBoot")
        self.assertEqual(bsdp[7], b"\x81\x00\x00\x01")
        self.assertNotIn(8, bsdp)
        self.assertEqual(bsdp[4], b"\x80\x00")

    def test_rescue_dhcp_keeps_netboot_without_advertising_a_default_router(self):
        mac = bytes.fromhex("020000000042")
        packets = {
            "offer": self.server["build_offer"](1234, 0, mac, "127.0.0.15"),
            "ack-list": self.server["build_ack"](1234, 0, mac, "127.0.0.15", 1),
            "ack-select": self.server["build_ack"](1234, 0, mac, "127.0.0.15", 2),
        }
        for name, packet in packets.items():
            with self.subTest(reply=name):
                options = self.server["parse_options"](packet, 240)
                self.assertNotIn(3, options)
                self.assertEqual(options[54], socket.inet_aton("127.0.0.1"))
                self.assertEqual(options[66], b"127.0.0.1")
                self.assertEqual(options[67], b"nixos-netboot.efi")

    def test_only_ipxe_clients_are_sent_the_http_boot_url(self):
        is_ipxe_client = self.server["is_ipxe_client"]
        # Firmware PXE (OVMF) sends neither BSDP nor iPXE options: it must get the TFTP bootfile.
        self.assertFalse(is_ipxe_client({53: b"\x01"}))
        self.assertFalse(is_ipxe_client({53: b"\x01", 43: b"\x01\x01\x01"}))
        self.assertTrue(is_ipxe_client({53: b"\x01", 77: b"iPXE"}))
        self.assertTrue(is_ipxe_client({53: b"\x01", 175: b"\x01\x01\x01"}))

    def test_select_ack_confirms_selection_instead_of_reporting_failure(self):
        bsdp = self.server["parse_options"](self.server["build_bsdp_select_ack"](), 0)
        self.assertEqual(bsdp[1], b"\x02")
        self.assertEqual(bsdp[8], b"\x81\x00\x00\x01")

    def test_reserved_mac_keeps_its_address_whatever_the_pool_holds(self):
        server = self.server
        server["leases"]["127.0.0.10"] = "aa:bb:cc:dd:ee:ff"
        self.assertEqual(server["allocate_ip"]("02:00:00:00:00:42"), "127.0.0.15")


if __name__ == "__main__":
    unittest.main()
