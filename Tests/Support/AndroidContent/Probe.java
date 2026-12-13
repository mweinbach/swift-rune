package dev.rune;

import java.io.ByteArrayInputStream;
import java.util.Arrays;

public final class Probe {
    public static void main(String[] args) throws Exception {
        assert RuneContent.LIMIT == 25 * 1024 * 1024;
        String[] exposed = RuneContent.types();
        exposed[0] = "changed";
        assert RuneContent.index("Image/PNG") == 0;
        assert RuneContent.index(" image/jpg ; quality=90") == 1;
        assert RuneContent.index("IMAGE/GIF") == 2;
        assert RuneContent.index("image/webp") == 3;
        assert RuneContent.index("image/svg+xml") == -1;
        assert RuneContent.index("image/*") == -1;
        assert RuneContent.index("application/octet-stream") == -1;
        byte[] link = RuneContent.encodeLink("a");
        byte[] payload = {1, 2, 3};
        assert Arrays.equals(RuneContent.read(new ByteArrayInputStream(payload), link, 3),
                             new byte[] {97, 1, 2, 3});
        assert RuneContent.read(new ByteArrayInputStream(payload), link, 2) == null;
        assert RuneContent.read(new ByteArrayInputStream(new byte[0]), link, 1) == null;
        assert RuneContent.read(null, link, 3) == null;
        assert RuneContent.encodeLink(new String(new char[16385])).length == 0;
        assert RuneContent.read(new ByteArrayInputStream(payload), new byte[16385], 3) == null;
    }
}
