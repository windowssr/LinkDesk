#!/usr/bin/python3
"""Compressed DNS packets, multiple phones, TTL expiry, and hostile input bounds."""
import importlib.util
from pathlib import Path
import struct
import time

spec = importlib.util.spec_from_file_location('linkdesk_dns', Path(__file__).resolve().parents[1] / 'backend/service.py')
service = importlib.util.module_from_spec(spec)
spec.loader.exec_module(service)
def wire(name):
    return b''.join(bytes([len(label)]) + label.encode() for label in name.rstrip('.').split('.')) + b'\0'
def rr(owner, kind, value, ttl=120):
    return owner + struct.pack('!HHIH', kind, 0x8001, ttl, len(value)) + value
name = service.MDNS_TYPES[1]
question = wire(name) + struct.pack('!HH', 12, 1)
prefix = struct.pack('!6H', 0, 0x8400, 1, 1, 0, 2) + question
instance_offset = len(prefix) + 2 + 10
instance = b'\x0aadb-PHONE1\xc0\x0c'
ptr = rr(b'\xc0\x0c', 12, instance)
srv_name = struct.pack('!H', 0xc000 | instance_offset)
host = wire('phone.local.')
srv = rr(srv_name, 33, struct.pack('!HHH', 0, 0, 39149) + host)
packet = prefix + ptr + srv + rr(host, 1, b'\xc0\xa8\x00\x65')
records = service.dns_records(packet)
assert len(records) == 3
now = time.monotonic()
cache = {}
for owner, kind, ttl, value in records:
    key = (owner, kind, value.lower()) if kind == 12 else (owner, kind)
    cache[key] = (now + ttl, value)
found, missing = service.discovered_dns(cache, now)
assert found == [{'id':'adb-PHONE1', 'kind':'connect', 'endpoint':'192.168.0.101:39149'}] and not missing
cache[(name, 12, 'adb-phone2.' + name)] = (now + 120, 'adb-PHONE2.' + name)
cache[('adb-phone2.' + name, 33)] = (now + 120, (39150, 'phone.local.'))
assert len(service.discovered_dns(cache, now)[0]) == 2
assert not service.discovered_dns(cache, now + 121)[0]
print('PASS: compressed PTR/SRV/A records; multiple phone instances; TTL expiry')
for bad in (b'\xc0\x00', b'\xc0', b'\x3fshort', b'\x80', b'\xc0\xff'):
    try: service.dns_name(bad, 0)
    except (ValueError, UnicodeError): pass
    else: raise AssertionError('malformed name accepted')
for end in range(len(packet)):
    try: service.dns_records(packet[:end])
    except (ValueError, UnicodeError, struct.error): pass
assert service.dns_records(struct.pack('!6H', 0, 0x8000, 0, 513, 0, 0)) == []
assert service.dns_records(struct.pack('!6H', 0, 0, 0, 0, 0, 0)) == []
print('PASS: pointer loops, invalid labels, truncated packets and oversized record counts bounded')
