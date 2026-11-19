import com.example.phonevision.protocol.ControlCodec;
import com.example.phonevision.pairing.*;
import java.io.*;
import java.util.HexFormat;

public class Harness {
    static final HexFormat HEX = HexFormat.of();
    static String phoneFlow(MessageIo io, String pin, String fp) {
        Object first = io.receive();
        if (!(first instanceof com.example.phonevision.protocol.PairStart)) throw new IllegalStateException("expected PairStart, got " + first);
        return PairingFlow.INSTANCE.phone(io, pin, fp, () -> "token-from-java");
    }
    public static void main(String[] a) throws Exception {
        BufferedReader in = new BufferedReader(new InputStreamReader(System.in));
        PrintStream out = System.out;
        switch (a[0]) {
            case "roundtrip" -> {
                // Each line: hex of a Swift-encoded envelope. Print Kotlin's re-encoding and toString.
                String line;
                while ((line = in.readLine()) != null) {
                    if (line.isBlank()) continue;
                    try {
                        Object m = ControlCodec.INSTANCE.decode(HEX.parseHex(line.trim()));
                        out.println(HEX.formatHex(ControlCodec.INSTANCE.encode(m)) + " " + m);
                    } catch (Exception e) { out.println("ERROR " + e + " cause=" + e.getCause()); }
                }
            }
            case "desktop", "phone" -> {
                MessageIo io = new MessageIo() {
                    public void send(Object m) { out.println(HEX.formatHex(ControlCodec.INSTANCE.encode(m))); out.flush(); }
                    public Object receive() {
                        try { String l = in.readLine(); if (l == null) throw new EOFException(); return ControlCodec.INSTANCE.decode(HEX.parseHex(l.trim())); }
                        catch (IOException e) { throw new UncheckedIOException(e); }
                    }
                };
                try {
                    String token = a[0].equals("desktop")
                        ? PairingFlow.INSTANCE.desktop(io, "JavaPC", a[2], () -> a[1])
                        : phoneFlow(io, a[1], a[2]);
                    System.err.println("JAVA OK token=" + token);
                } catch (Exception e) { System.err.println("JAVA FAIL " + e.getMessage()); System.exit(2); }
            }
        }
    }
}
