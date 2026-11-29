package local.linkdesk.android;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.regex.Pattern;

public class WireCryptoTest {
    private static String fixture;
    private static String get(String key) {
        java.util.regex.Matcher m=Pattern.compile("\""+Pattern.quote(key)+"\"\\s*:\\s*\"([^\"]*)\"").matcher(fixture);
        if(!m.find())throw new AssertionError("Missing fixture "+key);return m.group(1);
    }
    private static byte[] bytes(String key){return WireCrypto.unb64(get(key));}
    private static void check(boolean v){if(!v)throw new AssertionError("Crypto vector mismatch");}
    public static void main(String[] args) throws Exception {
        fixture=new String(Files.readAllBytes(Paths.get(args[0])),StandardCharsets.UTF_8);
        byte[] key=bytes("key");String pair=get("pair");
        check(WireCrypto.macProof(key,pair,get("macNonce")).equals(get("macProof")));
        check(WireCrypto.phoneProof(key,pair,get("macNonce"),get("phoneNonce")).equals(get("phoneProof")));
        WireCrypto session=new WireCrypto(key,pair,bytes("macNonce"),bytes("phoneNonce"),false);
        byte[] plain=new byte[]{1};byte[] json="{\"type\":\"reply\"}".getBytes(StandardCharsets.UTF_8);
        plain=Arrays.copyOf(plain,plain.length+json.length);System.arraycopy(json,0,plain,1,json.length);
        check(WireCrypto.b64(session.seal(plain)).equals(get("phonePacket")));
        check(new String(session.open(bytes("macPacket")),1,18,StandardCharsets.UTF_8).equals("{\"type\":\"fixture\"}"));
        try{session.open(bytes("macPacket"));throw new AssertionError("Replay accepted");}catch(IllegalArgumentException expected){}
        WireCrypto fresh=new WireCrypto(key,pair,bytes("macNonce"),bytes("phoneNonce"),false);
        byte[] bad=bytes("macPacket");bad[bad.length-1]^=1;
        try{fresh.open(bad);throw new AssertionError("Tampering accepted");}catch(javax.crypto.AEADBadTagException expected){}
        fresh.open(bytes("macPacket"));
        System.out.println("PASS: Java matches independent HMAC/HKDF/AES-GCM vectors; tampering and replay rejected");
    }
}
