package com.englishpod.qr;

import java.util.Objects;

/**
 * Standalone JVM checks (no Android SDK, network or additional test dependencies).
 * From android/: javac --release 17 -d "$testDir" src/{main,test}/java/com/englishpod/qr/DeviceDisplayName*.java
 * Then: java -cp "$testDir" com.englishpod.qr.DeviceDisplayNameTest
 */
public final class DeviceDisplayNameTest {
    public static void main(String[] args) {
        check("Google Pixel 9", "Google", "Google", "Pixel 9");
        check("Redmi Note 12", "Redmi", "Xiaomi", "Note 12");
        check("Redmi Note 12", "redmi", "Xiaomi", "  Redmi  Note\t12 ");
        check("Xiaomi 14", "Redmi", "xiaomi", "Xiaomi 14");
        check("HONOR-90", "Honor", "Honor", "HONOR-90");
        check("Mi Mix 4", "Mi", "Xiaomi", "Mix 4");
        check("Samsung SM-123", "unknown", "Samsung", "SM-123");
        check("SM-123", null, "generic", "SM-123");
        check("Example Edition 4 Pro Max 2026", "ExampleMobile", "OEM", "Example Edition 4 Pro Max 2026");
        check("Brand 1234567890123456789012345🚀", "Brand", "OEM", "1234567890123456789012345🚀");
        for (String missing : new String[] {null, "", "   ", " UnKnOwN ", "generic", "Android",
                "Android device", "ACME", "OEM", "<unknown>"}) {
            check(null, "Acme", "OEM", missing);
        }
    }

    private static void check(String expected, String brand, String manufacturer, String model) {
        String actual = DeviceDisplayName.from(brand, manufacturer, model);
        if (!Objects.equals(actual, expected)) {
            throw new AssertionError("Expected " + expected + ", got " + actual);
        }
    }
}
