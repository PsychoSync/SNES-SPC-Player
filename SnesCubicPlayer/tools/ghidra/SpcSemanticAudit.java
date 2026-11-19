// Bounded ordinary-ARAM fixtures, not SPC driver or hardware-control approval.
// @category SPC

import java.nio.file.*;
import java.util.HexFormat;
import com.google.gson.*;
import ghidra.app.script.GhidraScript;
import ghidra.app.cmd.disassemble.DisassembleCommand;
import ghidra.app.emulator.EmulatorHelper;
import ghidra.program.model.address.Address;

public class SpcSemanticAudit extends GhidraScript {
    @Override
    public void run() throws Exception {
        String[] args = getScriptArgs();
        if (args.length != 1) throw new IllegalArgumentException("output JSON required");
        if (!currentProgram.getLanguageID().toString().equals("spc700:LE:16:default"))
            throw new IllegalArgumentException("SPC700 language required");
        String[] names = {"mov-dp-a", "mov-dp-x", "mov-dp-y", "mov-a-dp",
                          "mov-x-dp", "mov-y-dp", "mov-abs-a", "mov-a-abs",
                          "jmp-absolute", "call-absolute"};
        String[] codes = {"c440", "d840", "cb40", "e440", "f840", "eb40", "c50030", "e50030",
                          "5f0030", "3f0030"};
        String[] resultRegisters = {null, null, null, "A", "X", "Y", null, "A", "PC", "PC"};
        int[] targets = {0x40, 0x40, 0x40, 0, 0, 0, 0x3000, 0, 0, 0};
        int[] expected = {0x5a, 0x44, 0x66, 0x34, 0x34, 0x34, 0x5a, 0x34, 0x3000, 0x3000};
        for (int i = 0; i < codes.length; i++)
            currentProgram.getMemory().setBytes(toAddr(0x200 + i * 16),
                HexFormat.of().parseHex(codes[i]));
        JsonArray cases = new JsonArray();
        int mismatches = 0, errors = 0;
        for (int i = 0; i < names.length; i++) {
            monitor.checkCancelled();
            Address entry = toAddr(0x200 + i * 16);
            if (!new DisassembleCommand(entry, null, false).applyTo(currentProgram, monitor))
                throw new IllegalStateException("fixture disassembly failed: " + names[i]);
            JsonObject row = new JsonObject();
            row.addProperty("name", names[i]);
            row.addProperty("hex", codes[i]);
            row.addProperty("assembly", getInstructionAt(entry).toString());
            row.addProperty("expected", expected[i]);
            row.addProperty("destination", resultRegisters[i] == null ?
                            String.format("ram:%04x", targets[i]) : resultRegisters[i]);
            JsonArray pcode = new JsonArray();
            for (var op : getInstructionAt(entry).getPcode()) pcode.add(op.toString());
            row.add("pcode", pcode);
            EmulatorHelper emulator = new EmulatorHelper(currentProgram);
            try {
                emulator.writeRegister("PC", entry.getOffset());
                emulator.writeRegister("SP", 0x1ff);
                emulator.writeRegister("PSW", 0);
                emulator.writeRegister("A", 0x5a);
                emulator.writeRegister("X", 0x44);
                emulator.writeRegister("Y", 0x66);
                byte[] pointer = {(byte)0x34, (byte)0x12};
                emulator.writeMemory(toAddr(0x40), pointer);
                emulator.writeMemory(toAddr(0x3000), pointer);
                for (int probe : new int[]{0x1234, 0x1278, 0x129a})
                    emulator.writeMemoryValue(toAddr(probe), 1, 0x77);
                if (!emulator.step(monitor)) {
                    row.addProperty("error", emulator.getLastError());
                    errors++;
                } else {
                    int actual = resultRegisters[i] == null ?
                        Byte.toUnsignedInt(emulator.readMemoryByte(toAddr(targets[i]))) :
                        emulator.readRegister(resultRegisters[i]).intValue() &
                            (resultRegisters[i].equals("PC") ? 0xffff : 0xff);
                    row.addProperty("actual", actual);
                    row.addProperty("matches", actual == expected[i]);
                    if (actual != expected[i]) mismatches++;
                    JsonObject probes = new JsonObject();
                    for (int probe : new int[]{0x40, 0x3000, 0x1234, 0x1278, 0x129a})
                        probes.addProperty(String.format("%04x", probe),
                            Byte.toUnsignedInt(emulator.readMemoryByte(toAddr(probe))));
                    row.add("ram_after_step", probes);
                }
            } finally {
                emulator.dispose();
            }
            cases.add(row);
        }
        JsonObject result = new JsonObject();
        result.addProperty("status", errors != 0 ? "incomplete" :
            mismatches != 0 ? "semantic-counterexamples-found" : "bounded-fixtures-match");
        result.addProperty("language", currentProgram.getLanguageID().toString());
        result.addProperty("control_authorized", false);
        result.addProperty("fixtures", cases.size());
        result.addProperty("execution_errors", errors);
        result.addProperty("semantic_mismatches", mismatches);
        result.addProperty("limits", "Eight ordinary-ARAM MOV fixtures at direct page zero plus absolute JMP/CALL targets. No DSP/ports, driver commands, flags, CALL/RET stack semantics, whole-ISA proof or hardware acceptance.");
        result.add("cases", cases);
        Files.writeString(Path.of(args[0]), new GsonBuilder().setPrettyPrinting().create().toJson(result));
        println("SPC_SEMANTIC_AUDIT fixtures=" + cases.size() + " mismatches=" + mismatches +
                " execution_errors=" + errors);
    }
}
