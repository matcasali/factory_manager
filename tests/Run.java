import org.squiddev.cobalt.*;
import org.squiddev.cobalt.compiler.LoadState;
import org.squiddev.cobalt.function.LibFunction;
import org.squiddev.cobalt.function.LuaFunction;
import org.squiddev.cobalt.lib.Bit32Lib;
import org.squiddev.cobalt.lib.CoreLibraries;
import org.squiddev.cobalt.lib.system.ResourceLoader;
import org.squiddev.cobalt.lib.system.SystemBaseLib;

import java.io.File;
import java.io.FileInputStream;
import java.nio.file.Files;

// Minimal host: Cobalt 0.9.9 (same VM as CC:Tweaked 1.120.2) + a few real-disk helpers.
public class Run {
    public static void main(String[] args) throws Exception {
        LuaState state = LuaState.builder().build();
        CoreLibraries.debugGlobals(state);
        Bit32Lib.add(state);
        new SystemBaseLib(ResourceLoader.FILES, System.in, System.out).add(state);
        LuaTable g = state.globals();
        g.rawset("__epoch", LibFunction.create(s -> ValueFactory.valueOf((double) System.currentTimeMillis())));
        g.rawset("__nanos", LibFunction.create(s -> ValueFactory.valueOf((double) System.nanoTime())));
        g.rawset("__readfile", LibFunction.create((s, p) -> {
            try { return ValueFactory.valueOf(Files.readAllBytes(new File(p.checkString()).toPath())); }
            catch (Exception e) { return Constants.NIL; }
        }));
        g.rawset("__writefile", LibFunction.create((s, p, d) -> {
            try { LuaString ls = d.checkLuaString(); byte[] b = new byte[ls.length()]; ls.copyTo(b, 0); Files.write(new File(p.checkString()).toPath(), b); return Constants.TRUE; }
            catch (Exception e) { return Constants.FALSE; }
        }));
        g.rawset("__exists", LibFunction.create((s, p) -> ValueFactory.valueOf(new File(p.checkString()).exists())));
        g.rawset("__isdir", LibFunction.create((s, p) -> ValueFactory.valueOf(new File(p.checkString()).isDirectory())));
        g.rawset("__list", LibFunction.create((s, p) -> {
            LuaTable t = new LuaTable();
            String[] names = new File(p.checkString()).list();
            if (names != null) { java.util.Arrays.sort(names); for (int i = 0; i < names.length; i++) t.rawset(i + 1, ValueFactory.valueOf(names[i])); }
            return t;
        }));
        LuaTable argt = new LuaTable();
        for (int i = 1; i < args.length; i++) argt.rawset(i, ValueFactory.valueOf(args[i]));
        g.rawset("arg", argt);
        LuaFunction f = LoadState.load(state, new FileInputStream(args[0]), "@" + args[0], g);
        try {
            LuaThread.runMain(state, f);
        } catch (LuaError e) {
            System.out.println("LUA ERROR: " + e.getMessage());
            System.exit(1);
        }
    }
}
