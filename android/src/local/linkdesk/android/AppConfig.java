package local.linkdesk.android;

import android.content.Context;
import android.content.SharedPreferences;
import android.net.Uri;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import java.security.KeyStore;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;
import org.json.JSONArray;
import org.json.JSONObject;

public final class AppConfig {
    private static SharedPreferences prefs(Context c){return c.getSharedPreferences("linkdesk-private",Context.MODE_PRIVATE);}
    private static SecretKey key() throws Exception {
        KeyStore store=KeyStore.getInstance("AndroidKeyStore");store.load(null);
        String alias="linkdesk-private-pairing";
        if(!store.containsAlias(alias)){
            KeyGenerator generator=KeyGenerator.getInstance("AES","AndroidKeyStore");
            generator.init(new KeyGenParameterSpec.Builder(alias,KeyProperties.PURPOSE_ENCRYPT|KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).setKeySize(256).build());
            generator.generateKey();
        }
        return (SecretKey)store.getKey(alias,null);
    }
    public static JSONObject pair(Context c) throws Exception {
        String value=prefs(c).getString("pair",null);if(value==null)return null;
        byte[] data=WireCrypto.unb64(value);if(data.length<28)throw new IllegalArgumentException("Invalid stored pairing");
        Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE,key(),new GCMParameterSpec(128,Arrays.copyOf(data,12)));
        return new JSONObject(new String(cipher.doFinal(data,12,data.length-12),java.nio.charset.StandardCharsets.UTF_8));
    }
    public static void savePair(Context c,JSONObject pair) throws Exception {
        if(pair==null){prefs(c).edit().remove("pair").commit();return;}
        Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");cipher.init(Cipher.ENCRYPT_MODE,key());
        byte[] encrypted=cipher.doFinal(pair.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8)),iv=cipher.getIV();
        byte[] result=Arrays.copyOf(iv,iv.length+encrypted.length);System.arraycopy(encrypted,0,result,iv.length,encrypted.length);
        if(!prefs(c).edit().putString("pair",WireCrypto.b64(result)).commit())throw new IllegalStateException("Cannot save pairing");
    }
    public static JSONArray shared(Context c){try{return new JSONArray(prefs(c).getString("shared","[]"));}catch(Exception e){return new JSONArray();}}
    public static void addShared(Context c,Uri uri){
        JSONArray files=shared(c);for(int i=0;i<files.length();i++)if(uri.toString().equals(files.optString(i)))return;
        files.put(uri.toString());prefs(c).edit().putString("shared",files.toString()).apply();
    }
}
