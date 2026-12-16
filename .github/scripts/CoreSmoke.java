import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;

public final class CoreSmoke {
    public static void main(String[] arguments) throws Exception {
        Path result = Path.of(arguments[0]);
        Class<?> loader = Class.forName("dev.stade.core.PackagedCoreNative");
        Object instance = loader.getField("INSTANCE").get(null);
        loader.getMethod("getLoaded").invoke(instance);
        Class.forName("dev.stade.core.Stade_core_ffiKt").getMethod("uniffiEnsureInitialized").invoke(null);
        String line = "CORE_SMOKE_OK " + System.getProperty("os.name") + " " + System.getProperty("os.arch") + " " + System.getProperty("java.home");
        Files.writeString(result, line + "\n", StandardCharsets.UTF_8);
    }
}
