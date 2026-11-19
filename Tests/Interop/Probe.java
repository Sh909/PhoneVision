import com.example.phonevision.protocol.*;
import com.example.phonevision.transport.*;
import com.example.phonevision.pairing.*;
import java.io.*;
import java.net.*;
import java.util.*;
import java.util.concurrent.atomic.*;

/** Fake Kotlin desktop: connects to a phone (USB plain or Wi-Fi TLS), streams N seconds, prints stats. */
public class Probe {
    public static void main(String[] a) throws Exception {
        String host = a[0]; int port = Integer.parseInt(a[1]); boolean wifi = a[2].equals("wifi"); int seconds = Integer.parseInt(a[3]);
        String pinFile = a.length > 4 ? a[4] : null;
        String codec = a.length > 5 ? a[5] : "h264";
        File trust = new File(System.getProperty("java.io.tmpdir"), "pv-probe-token.txt");
        Socket socket; FramedConnection conn; String fp = "";
        if (wifi) {
            Tls.ClientConnection c = Tls.INSTANCE.connect(host, port, 3000);
            socket = c.getSocket(); fp = c.getPeerFingerprint();
            System.out.println("TLS ok, phone fingerprint " + fp);
        } else { socket = new Socket(); socket.connect(new InetSocketAddress(host, port), 3000); }
        conn = new FramedConnection(socket, 8, () -> kotlin.Unit.INSTANCE);
        String token = trust.exists() ? new String(java.nio.file.Files.readAllBytes(trust.toPath())).trim() : "";
        HelloAck ack = Handshake.INSTANCE.asClient(conn, socket, "JavaProbe", "test", "probe-desktop-id", wifi ? token : "");
        System.out.println("HelloAck " + ack);
        if (ack.getPairingRequired()) {
            final String fpSeen = fp;
            String t = PairingFlow.INSTANCE.desktop(FramedConnectionKt.asMessageIo(conn), "JavaProbe", fpSeen, () -> {
                System.out.println("PIN requested; waiting for " + pinFile);
                try { File f = new File(pinFile); for (int i = 0; i < 600 && !f.exists(); i++) Thread.sleep(200);
                      return new String(java.nio.file.Files.readAllBytes(f.toPath())).trim(); } catch (Exception e) { return null; }
            });
            java.nio.file.Files.write(trust.toPath(), t.getBytes());
            System.out.println("PAIRED token saved");
        }
        AtomicInteger video = new AtomicInteger(), keys = new AtomicInteger(), audio = new AtomicInteger();
        AtomicLong bytes = new AtomicLong(), latSum = new AtomicLong();
        FileOutputStream dump = new FileOutputStream(a.length > 6 ? a[6] : "/dev/null");
        List<String> log = Collections.synchronizedList(new ArrayList<>());
        conn.start(new FramedConnection.Listener() {
            public void onControl(Object m) { String s = m.toString(); if (!(m instanceof Pong) && !(m instanceof CameraState)) System.out.println("CTRL " + (s.length() > 300 ? s.substring(0, 300) + "…" : s)); else log.add(s); }
            public void onVideo(VideoPacket p) { video.incrementAndGet(); if (p.isKeyframe()) keys.incrementAndGet(); bytes.addAndGet(p.getData().length);
                latSum.addAndGet(p.getSendTimeUs() - p.getCaptureTimeUs());
                try { dump.write(p.getData()); } catch (IOException e) {} }
            public void onAudio(VideoPacket p) { audio.incrementAndGet(); }
            public void onClosed(Throwable t) { System.out.println("CLOSED " + t); }
        });
        StreamConfig cfg = new StreamConfig(codec.equals("h265") ? VideoCodec.H265 : VideoCodec.H264, 1280, 720, 30, 4_000_000, 1, "", a.length > 7);
        conn.sendControl(new StartStream(cfg));
        long rtt = 0;
        for (int i = 0; i < seconds; i++) {
            long t0 = System.nanoTime() / 1000; conn.sendControl(new Ping(i, t0));
            Thread.sleep(1000);
            System.out.printf("t=%ds video=%d key=%d audio=%d kbps=%d phoneLat=%.1fms%n", i + 1, video.get(), keys.get(), audio.get(), bytes.get() * 8 / 1000 / (i + 1), video.get() > 0 ? latSum.get() / 1000.0 / video.get() : 0.0);
        }
        System.out.println("pongs/states: " + log.size() + (log.isEmpty() ? "" : " last=" + log.get(log.size() - 1)));
        conn.sendControl(new TakePhoto(1, CaptureDestination.DESKTOP, 1));
        Thread.sleep(1500);
        conn.sendControl(StopStream.INSTANCE); Thread.sleep(300); conn.close(); dump.close();
        System.exit(video.get() > 0 ? 0 : 1);
    }
}
