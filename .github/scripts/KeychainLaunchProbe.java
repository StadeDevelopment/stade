import java.awt.EventQueue;
import java.awt.Window;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.prefs.AbstractPreferences;
import java.util.prefs.Preferences;
import java.util.prefs.PreferencesFactory;

public final class KeychainLaunchProbe extends ClassLoader {
    private static final String PURPOSE_TYPE = "dev.stade.core.PlatformKeyPurpose";
    private static final String FUNCTIONS = "dev.stade.core.Stade_core_ffiKt";

    static {
        ClassLoader.registerAsParallelCapable();
    }

    public KeychainLaunchProbe(ClassLoader parent) {
        super(parent);
        Thread probe = new Thread(KeychainLaunchProbe::run, "keychain-launch-probe");
        probe.setContextClassLoader(this);
        probe.setDaemon(true);
        probe.start();
    }

    private static void run() {
        boolean passed = false;
        try {
            if (!Path.of(System.getProperty("user.home")).toRealPath().equals(Path.of(System.getenv("HOME")).toRealPath())) {
                throw new IllegalStateException("user.home is not HOME");
            }
            if (!MemoryPreferences.class.getName().equals(System.getProperty("java.util.prefs.PreferencesFactory"))) {
                throw new IllegalStateException("preferences are not isolated");
            }
            waitForWindow();
            record("WINDOW shown");
            passed = true;
            for (String purpose : System.getProperty("probe.purposes").split(",")) {
                passed &= roundTrip(purpose);
            }
            for (String codec : System.getProperty("probe.natives", "").split(",")) {
                if (!codec.isEmpty()) {
                    passed &= nativeLoads(codec);
                }
            }
        } catch (Throwable failure) {
            record("ERROR " + failure.getClass().getSimpleName() + " " + failure.getMessage());
            passed = false;
        }
        record(passed ? "RESULT PASS" : "RESULT FAIL");
        System.exit(passed ? 0 : 1);
    }

    private static boolean applicationStartedEventQueue() {
        for (Thread thread : Thread.getAllStackTraces().keySet()) {
            if (thread.getName().startsWith("AWT-EventQueue")) {
                return true;
            }
        }
        return false;
    }

    private static void waitForWindow() throws Exception {
        long deadline = System.currentTimeMillis() + Long.getLong("probe.windowMillis", 120_000L);
        while (System.currentTimeMillis() < deadline && !applicationStartedEventQueue()) {
            Thread.sleep(250);
        }
        while (System.currentTimeMillis() < deadline) {
            AtomicBoolean shown = new AtomicBoolean(false);
            EventQueue.invokeAndWait(() -> {
                for (Window window : Window.getWindows()) {
                    if (window.isShowing()) {
                        shown.set(true);
                    }
                }
            });
            if (shown.get()) {
                Thread.sleep(3000);
                return;
            }
            Thread.sleep(500);
        }
        throw new IllegalStateException("no window was shown");
    }

    private static boolean nativeLoads(String name) throws Exception {
        Object codec = Class.forName(name, true, ClassLoader.getSystemClassLoader()).getField("INSTANCE").get(null);
        boolean loaded = (Boolean) codec.getClass().getMethod("isAvailable").invoke(codec);
        record("NATIVE " + name + (loaded ? " loaded" : " refused"));
        return loaded;
    }

    private static boolean roundTrip(String name) throws Exception {
        ClassLoader loader = ClassLoader.getSystemClassLoader();
        Class<?> purposeType = Class.forName(PURPOSE_TYPE, true, loader);
        Class<?> functions = Class.forName(FUNCTIONS, true, loader);
        Object purpose = null;
        for (Object constant : purposeType.getEnumConstants()) {
            if (((Enum<?>) constant).name().equals(name)) {
                purpose = constant;
            }
        }
        if (purpose == null) {
            throw new IllegalArgumentException("unknown purpose " + name);
        }
        Method load = functions.getMethod("platformBindingKey", purposeType, boolean.class);
        Method delete = functions.getMethod("deletePlatformBindingKey", purposeType);
        String before = state(load, purpose, false);
        if (!before.equals("absent")) {
            record("KEYCHAIN " + name + " before " + before + " refused");
            return false;
        }
        String provisioned = state(load, purpose, true);
        byte[][] keys = new byte[2][];
        try {
            keys[0] = (byte[]) load.invoke(null, purpose, false);
            keys[1] = (byte[]) load.invoke(null, purpose, false);
        } catch (InvocationTargetException failure) {
            record("KEYCHAIN " + name + " provision " + provisioned + " read " + describe(failure));
            return false;
        } finally {
            try {
                delete.invoke(null, purpose);
            } catch (InvocationTargetException failure) {
                record("KEYCHAIN " + name + " delete " + describe(failure));
            }
        }
        boolean stable = keys[0].length == 32 && Arrays.equals(keys[0], keys[1]);
        Arrays.fill(keys[0], (byte) 0);
        Arrays.fill(keys[1], (byte) 0);
        String after = state(load, purpose, false);
        record("KEYCHAIN " + name + " provision " + provisioned + " stable " + stable + " after " + after);
        return provisioned.equals("present") && stable && after.equals("absent");
    }

    private static String state(Method load, Object purpose, boolean provision) throws Exception {
        try {
            byte[] key = (byte[]) load.invoke(null, purpose, provision);
            boolean valid = key != null && key.length == 32;
            if (key != null) {
                Arrays.fill(key, (byte) 0);
            }
            return valid ? "present" : "invalid";
        } catch (InvocationTargetException failure) {
            String type = failure.getCause() == null ? "unknown" : failure.getCause().getClass().getSimpleName();
            return type.equals("StoredIdentityNotFound") ? "absent" : describe(failure);
        }
    }

    private static String describe(InvocationTargetException failure) {
        Throwable cause = failure.getCause();
        return cause == null ? "error" : "error " + cause.getClass().getSimpleName() + " " + cause.getMessage();
    }

    private static synchronized void record(String line) {
        try {
            Files.writeString(Path.of(System.getProperty("probe.out")), line + "\n", StandardCharsets.UTF_8,
                    StandardOpenOption.CREATE, StandardOpenOption.APPEND);
        } catch (Exception ignored) {
            System.err.println("KEYCHAIN_PROBE_OUTPUT_FAILED");
        }
    }

    public static final class MemoryPreferences implements PreferencesFactory {
        private static final Preferences USER = new Node(null, "");
        private static final Preferences SYSTEM = new Node(null, "");

        @Override
        public Preferences userRoot() {
            return USER;
        }

        @Override
        public Preferences systemRoot() {
            return SYSTEM;
        }
    }

    private static final class Node extends AbstractPreferences {
        private final Map<String, String> values = new HashMap<>();
        private final Map<String, Node> children = new HashMap<>();

        Node(Node parent, String name) {
            super(parent, name);
        }

        @Override
        protected void putSpi(String key, String value) {
            values.put(key, value);
        }

        @Override
        protected String getSpi(String key) {
            return values.get(key);
        }

        @Override
        protected void removeSpi(String key) {
            values.remove(key);
        }

        @Override
        protected void removeNodeSpi() {
            values.clear();
        }

        @Override
        protected String[] keysSpi() {
            return values.keySet().toArray(new String[0]);
        }

        @Override
        protected String[] childrenNamesSpi() {
            return children.keySet().toArray(new String[0]);
        }

        @Override
        protected AbstractPreferences childSpi(String name) {
            return children.computeIfAbsent(name, key -> new Node(this, key));
        }

        @Override
        protected void syncSpi() {
        }

        @Override
        protected void flushSpi() {
        }
    }
}
