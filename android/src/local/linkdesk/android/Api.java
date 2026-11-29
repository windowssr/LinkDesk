package local.linkdesk.android;

import java.net.URL;
import javax.net.ssl.HttpsURLConnection;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import org.json.JSONObject;

public final class Api {
    public static String server(String value) throws Exception {
        URL url=new URL(value);
        if(!url.getProtocol().equals("https")||url.getHost().isEmpty()||url.getUserInfo()!=null||url.getQuery()!=null||url.getRef()!=null)
            throw new IllegalArgumentException("连接地址必须使用 HTTPS");
        return value.replaceAll("/+$","");
    }
    public static JSONObject request(String server,String path,String method,JSONObject data,String token) throws Exception {
        HttpsURLConnection connection=(HttpsURLConnection)new URL(server(server)+path).openConnection();
        connection.setConnectTimeout(10000);connection.setReadTimeout(15000);connection.setRequestMethod(method);
        if(token!=null)connection.setRequestProperty("Authorization","Bearer "+token);
        try{
            if(data!=null){connection.setDoOutput(true);connection.setRequestProperty("Content-Type","application/json");
                try(java.io.OutputStream out=connection.getOutputStream()){out.write(data.toString().getBytes(StandardCharsets.UTF_8));}}
            int status=connection.getResponseCode();
            if(status<200||status>=300)throw new IllegalStateException(status==401?"配对码已过期或已使用，请在电脑刷新配对码":"服务器暂时无法连接（"+status+"）");
            try(InputStream stream=connection.getInputStream();ByteArrayOutputStream out=new ByteArrayOutputStream()){
                byte[] block=new byte[4096];int n;while((n=stream.read(block))!=-1){out.write(block,0,n);if(out.size()>131072)throw new IllegalStateException("服务器响应过大");}
                return new JSONObject(out.toString("UTF-8"));
            }
        }finally{connection.disconnect();}
    }
}
