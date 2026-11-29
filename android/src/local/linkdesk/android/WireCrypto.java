package local.linkdesk.android;

import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.Base64;
import javax.crypto.Cipher;
import javax.crypto.Mac;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/** Authenticated fresh-session keys; the relay never receives the pairing key. */
public final class WireCrypto {
    private final byte[] sendKey, receiveKey;
    private long sent = 0, received = -1;
    public static byte[] random() { byte[] v=new byte[32]; new SecureRandom().nextBytes(v); return v; }
    public static String b64(byte[] v) { return Base64.getUrlEncoder().withoutPadding().encodeToString(v); }
    public static byte[] unb64(String v) { return Base64.getUrlDecoder().decode(v); }
    private static byte[] text(String v) { return v.getBytes(StandardCharsets.UTF_8); }
    private static byte[] hmac(byte[] key, byte[] data) throws Exception {
        Mac mac=Mac.getInstance("HmacSHA256");mac.init(new SecretKeySpec(key,"HmacSHA256"));return mac.doFinal(data);
    }
    public static String macProof(byte[] key,String pair,String nonce) throws Exception {
        return b64(hmac(key,text("LD1|hello|mac|"+pair+"|"+nonce)));
    }
    public static String phoneProof(byte[] key,String pair,String macNonce,String phoneNonce) throws Exception {
        return b64(hmac(key,text("LD1|hello|phone|"+pair+"|"+macNonce+"|"+phoneNonce)));
    }
    public static boolean equalProof(String a,String b) {
        try { return MessageDigest.isEqual(unb64(a),unb64(b)); } catch(Exception e) { return false; }
    }
    public WireCrypto(byte[] key,String pair,byte[] macNonce,byte[] phoneNonce,boolean isMac) throws Exception {
        if(key.length!=32||macNonce.length!=32||phoneNonce.length!=32)throw new IllegalArgumentException("Invalid key or nonce");
        byte[] nonces=new byte[64];System.arraycopy(macNonce,0,nonces,0,32);System.arraycopy(phoneNonce,0,nonces,32,32);
        byte[] prk=hmac(MessageDigest.getInstance("SHA-256").digest(nonces),key);
        byte[] m=expand(prk,"LD1|"+pair+"|mac-to-phone"),p=expand(prk,"LD1|"+pair+"|phone-to-mac");
        sendKey=isMac?m:p;receiveKey=isMac?p:m;
    }
    private static byte[] expand(byte[] key,String info) throws Exception {
        byte[] data=text(info);data=Arrays.copyOf(data,data.length+1);data[data.length-1]=1;return hmac(key,data);
    }
    private static byte[] nonce(long sequence) { return ByteBuffer.allocate(12).putInt(0).putLong(sequence).array(); }
    public synchronized byte[] seal(byte[] plain) throws Exception {
        if(sent==Long.MAX_VALUE)throw new IllegalStateException("Session exhausted");
        long sequence=sent++;
        byte[] header=ByteBuffer.allocate(9).put((byte)1).putLong(sequence).array();
        Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE,new SecretKeySpec(sendKey,"AES"),new GCMParameterSpec(128,nonce(sequence)));
        cipher.updateAAD(header);byte[] ciphertext=cipher.doFinal(plain);
        byte[] packet=Arrays.copyOf(header,header.length+ciphertext.length);System.arraycopy(ciphertext,0,packet,header.length,ciphertext.length);
        return packet;
    }
    public synchronized byte[] open(byte[] packet) throws Exception {
        if(packet.length<25||packet.length>1048576||packet[0]!=1)throw new IllegalArgumentException("Invalid packet");
        long sequence=ByteBuffer.wrap(packet,1,8).getLong();
        if(sequence<0||sequence<=received)throw new IllegalArgumentException("Replayed packet");
        Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE,new SecretKeySpec(receiveKey,"AES"),new GCMParameterSpec(128,nonce(sequence)));
        cipher.updateAAD(packet,0,9);byte[] plain=cipher.doFinal(packet,9,packet.length-9);
        received=sequence;return plain;
    }
}
