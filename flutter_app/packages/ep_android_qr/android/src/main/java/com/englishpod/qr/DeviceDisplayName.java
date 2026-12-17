package com.englishpod.qr;

/** Public product information only. Dart supplies the generic Android fallback. */
final class DeviceDisplayName {
    private DeviceDisplayName() {}

    static String from(String brand, String manufacturer, String model) {
        brand = clean(brand);
        manufacturer = clean(manufacturer);
        model = clean(model);
        if (model.isEmpty() || model.equalsIgnoreCase(brand)
                || model.equalsIgnoreCase(manufacturer)) {
            return null;
        }

        // BRAND is the consumer-facing brand. MODEL may already include it
        // or the manufacturer, or it may only be an OEM model code.
        String prefix = brand.isEmpty() ? manufacturer : brand;
        if (prefix.isEmpty() || startsWithName(model, brand)
                || startsWithName(model, manufacturer)) {
            return model;
        }

        // Keep the distinguishing model suffix within the sync name limit.
        String combined = prefix + " " + model;
        return combined.codePointCount(0, combined.length()) <= 32 ? combined : model;
    }

    private static boolean startsWithName(String model, String name) {
        int length = name.length();
        return length > 0 && model.regionMatches(true, 0, name, 0, length)
                && (model.length() == length || !Character.isLetter(model.codePointAt(length)));
    }

    private static String clean(String value) {
        if (value == null) return "";
        String text = value.replaceAll("[<>&\"']", "")
                .replaceAll("[\\p{Cc}\\p{Z}]+", " ").trim();
        if (text.equalsIgnoreCase("unknown") || text.equalsIgnoreCase("null")
                || text.equalsIgnoreCase("generic") || text.equalsIgnoreCase("Android")
                || text.equalsIgnoreCase("Android device")) {
            return "";
        }
        return text;
    }
}
