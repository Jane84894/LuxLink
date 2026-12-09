import hashlib
import ipaddress
from pathlib import Path
import time
import unittest

from pairing import Pairing
from test_bridge import HttpsTests


class PairingHTTPTests(unittest.TestCase):
    def setUp(self):
        fixture = HttpsTests()
        fixture.setUp()
        self.addCleanup(fixture.doCleanups)
        self.fixture = fixture
        self.pair = Pairing(Path(fixture.tmp.name), fixture.cert.read_text(), ipaddress.IPv4Address("127.0.0.1"))
        fixture.server.pairing = self.pair
        self.win = {"window":"a"*32,"expires":int(time.time()+55)}
        self.pair.put("open.json",self.win)
        self.nonce = "c"*64
        self.commit = hashlib.sha256(bytes.fromhex(self.nonce)).hexdigest()

    def post(self, action, data):
        import json
        return self.fixture.request(path="/v1/pair/"+action, body=json.dumps(data))

    def test_two_confirmations_then_restore(self):
        status, begin = self.post("begin",{"nonce":self.commit})
        self.assertEqual(200,status)
        self.assertFalse(self.pair.read("pending.json"))
        self.assertEqual(409,self.post("begin",{"nonce":self.commit})[0])
        proof={"id":begin["id"],"nonce":self.nonce}
        self.assertEqual(403,self.post("reveal",dict(proof,nonce="e"*64))[0])
        self.assertEqual(200,self.post("reveal",proof)[0])
        pending=self.pair.read("pending.json")
        digest=hashlib.sha256(b"LuxLink Pair 1\x00"+self.pair.pin+bytes.fromhex(self.nonce)+bytes.fromhex(begin["challenge"])).digest()
        self.assertEqual(f"{int.from_bytes(digest[:4],'big')%1000000:06d}",pending["code"])
        self.assertEqual(403,self.post("poll",proof)[0])
        self.assertEqual(200,self.post("confirm",proof)[0])
        self.assertEqual((200,{"state":"pending"}),self.post("poll",proof))
        self.assertFalse(self.pair.read("peer.json"))
        self.pair.put("approve.json",{"window":pending["window"],"id":pending["id"]})
        status,result=self.post("poll",proof)
        self.assertEqual(200,status)
        self.assertEqual("paired",result["state"])
        self.assertEqual(64,len(result["token"]))
        self.assertEqual((200,result),self.post("poll",proof))
        self.assertEqual(403,self.post("poll",dict(proof,nonce="f"*64))[0])
        self.assertEqual(401,self.fixture.request()[0])
        self.fixture.token=result["token"]
        self.assertEqual((200,{"state":"active"}),self.fixture.request())

    def test_local_approval_is_not_windows_confirmation(self):
        _, begin = self.post("begin",{"nonce":self.commit})
        proof={"id":begin["id"],"nonce":self.nonce}
        self.post("reveal",proof)
        self.pair.put("approve.json",{"window":self.win["window"],"id":begin["id"]})
        self.assertEqual(403,self.post("poll",proof)[0])
        self.assertFalse(self.pair.read("peer.json"))
        self.pair.put("open.json",dict(self.win,expires=int(time.time()-1)))
        self.assertEqual(403,self.pair.handle("127.0.0.1","poll",proof)[0])
