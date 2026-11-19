// Observation-seeded SPC analysis. Static output never authorizes runtime controls.
// @category SPC

import java.io.*;
import java.nio.file.*;
import java.util.*;
import com.google.gson.*;
import ghidra.app.script.GhidraScript;
import ghidra.app.cmd.disassemble.DisassembleCommand;
import ghidra.app.decompiler.*;
import ghidra.app.util.PseudoDisassembler;
import ghidra.program.model.lang.*;
import ghidra.program.model.address.*;
import ghidra.program.model.listing.*;
import ghidra.program.model.mem.*;
import ghidra.program.model.symbol.SourceType;

public class SpcEvidence extends GhidraScript {
    @Override
    public void run() throws Exception {
        String[] args = getScriptArgs();
        if (args.length != 3) throw new IllegalArgumentException("seed JSON, output JSON, function cap required");
        JsonObject seed = JsonParser.parseString(Files.readString(Path.of(args[0]))).getAsJsonObject();
        if (!currentProgram.getLanguageID().toString().equals(seed.get("language").getAsString()))
            throw new IllegalArgumentException("SPC700 language mismatch");
        Memory memory = currentProgram.getMemory();
        int[] boundaries = {0xf0, 0x100, 0x200, 0xffc0};
        for (int boundary : boundaries) memory.split(memory.getBlock(toAddr(boundary)), toAddr(boundary));
        String[] names = {"direct_page", "hardware_registers", "stack", "aram", "ipl_underlay"};
        MemoryBlock[] blocks = memory.getBlocks();
        for (int i = 0; i < blocks.length; i++) {
            blocks[i].setName(names[i]);
            blocks[i].setWrite(true);
            blocks[i].setExecute(i != 1);
            blocks[i].setVolatile(i == 1);
        }
        String[] registers = {"TEST", "CONTROL", "DSP_ADDR", "DSP_DATA", "CPU_PORT0", "CPU_PORT1",
                              "CPU_PORT2", "CPU_PORT3", "AUX0", "AUX1", "TIMER0_TARGET",
                              "TIMER1_TARGET", "TIMER2_TARGET", "TIMER0", "TIMER1", "TIMER2"};
        for (int i = 0; i < registers.length; i++)
            createLabel(toAddr(0xf0 + i), registers[i], false, SourceType.ANALYSIS);
        JsonArray observed = seed.getAsJsonArray("instructions");
        Set<Integer> starts = new HashSet<>();
        for (JsonElement e : observed) {
            JsonObject row = e.getAsJsonObject();
            int pc = row.get("pc").getAsInt();
            starts.add(pc);
        }
        // Do not decode speculative branch paths into operands of observed instructions.
        for (JsonElement e : observed) {
            monitor.checkCancelled();
            Address address = toAddr(e.getAsJsonObject().get("pc").getAsInt());
            new DisassembleCommand(address, null, false).applyTo(currentProgram, monitor);
        }
        JsonArray decoded = new JsonArray();
        int missing = 0;
        int listingOverlaps = 0;
        PseudoDisassembler perPc = new PseudoDisassembler(currentProgram);
        for (JsonElement e : observed) {
            JsonObject row = e.getAsJsonObject();
            int pc = row.get("pc").getAsInt();
            Instruction instruction = getInstructionAt(toAddr(pc));
            JsonObject output = new JsonObject();
            output.addProperty("pc", pc);
            output.addProperty("expected_bytes", row.get("hex").getAsString());
            if (instruction == null) {
                Instruction containing = getInstructionContaining(toAddr(pc));
                output.addProperty("outside_listing", true);
                output.addProperty("listing_overlap", containing != null);
                if (containing != null) listingOverlaps++;
                try {
                    instruction = perPc.disassemble(toAddr(pc));
                } catch (InsufficientBytesException | UnknownInstructionException | UnknownContextException exc) {
                    output.addProperty("error", "per-PC decoding failed: " + exc.getMessage());
                }
            }
            if (instruction != null) {
                String bytes = HexFormat.of().formatHex(instruction.getBytes());
                output.addProperty("bytes", bytes);
                output.addProperty("assembly", instruction.toString());
                output.addProperty("pcode_ops", instruction.getPcode().length);
                if (!bytes.equals(row.get("hex").getAsString())) {
                    output.addProperty("error", "instruction length/bytes disagree with dynamic core");
                    missing++;
                }
            } else {
                missing++;
            }
            decoded.add(output);
        }
        for (JsonElement e : seed.getAsJsonArray("sites")) {
            JsonObject site = e.getAsJsonObject();
            Address address = toAddr(site.get("pc").getAsInt());
            String annotation = "Observed " + site.get("kind").getAsString() + " address $" +
                Integer.toHexString(site.get("address").getAsInt()) + ", hits=" + site.get("hits").getAsLong();
            String prior = getEOLComment(address);
            setEOLComment(address, prior == null ? annotation : prior + "\n" + annotation);
        }
        Set<Integer> targets = new TreeSet<>();
        for (JsonElement e : seed.getAsJsonArray("calls")) {
            int target = e.getAsJsonObject().get("target").getAsInt();
            if (starts.contains(target)) targets.add(target);
        }
        Set<Integer> hardwareContexts = new HashSet<>();
        for (JsonElement e : seed.getAsJsonArray("sites"))
            hardwareContexts.add(e.getAsJsonObject().get("context_entry").getAsInt());
        List<Integer> orderedTargets = new ArrayList<>(targets);
        orderedTargets.sort(Comparator.comparingInt((Integer t) -> hardwareContexts.contains(t) ? 0 : 1)
                            .thenComparingInt(t -> t));
        JsonArray functions = new JsonArray();
        int cap = Integer.parseInt(args[2]);
        DecompInterface decompiler = new DecompInterface();
        try {
            if (!decompiler.openProgram(currentProgram))
                throw new IOException("decompiler could not open SPC program: " + decompiler.getLastMessage());
            for (int target : orderedTargets) {
                if (functions.size() >= cap) break;
                monitor.checkCancelled();
                JsonObject output = new JsonObject();
                output.addProperty("entry", target);
                output.addProperty("evidence", "observed call target, not inferred semantic handler");
                JsonArray contextSites = new JsonArray();
                for (JsonElement e : seed.getAsJsonArray("sites"))
                    if (e.getAsJsonObject().get("context_entry").getAsInt() == target)
                        contextSites.add(e);
                output.add("observed_context_sites", contextSites);
                Function function = getFunctionAt(toAddr(target));
                if (function == null)
                    function = createFunction(toAddr(target), "observed_call_" + Integer.toHexString(target));
                if (function == null) {
                    output.addProperty("error", "could not create non-overlapping function");
                } else {
                    DecompileResults result = decompiler.decompileFunction(function, 5, monitor);
                    output.addProperty("name", function.getName());
                    output.addProperty("completed", result.decompileCompleted());
                    output.addProperty("diagnostic", result.getErrorMessage());
                    if (result.decompileCompleted() && result.getDecompiledFunction() != null)
                        output.addProperty("c", result.getDecompiledFunction().getC());
                }
                functions.add(output);
            }
        } finally {
            decompiler.dispose();
        }
        JsonObject result = new JsonObject();
        result.addProperty("status", missing == 0 ? "complete" : "partial");
        result.addProperty("analysis_id", seed.get("analysis_id").getAsInt());
        result.addProperty("snapshot_sha256", seed.get("snapshot_sha256").getAsString());
        result.addProperty("ram_sha256", seed.get("ram_sha256").getAsString());
        result.addProperty("language", currentProgram.getLanguageID().toString());
        result.addProperty("control_authorized", false);
        result.addProperty("missing_or_mismatched_instructions", missing);
        result.addProperty("listing_overlap_count", listingOverlaps);
        result.addProperty("observed_call_targets", targets.size());
        result.addProperty("function_cap", cap);
        result.add("instructions", decoded);
        result.add("functions", functions);
        result.add("observed_calls", seed.getAsJsonArray("calls"));
        result.add("hardware_observations", seed.getAsJsonArray("sites"));
        result.add("excluded_execution", seed.getAsJsonArray("excluded_execution"));
        result.addProperty("limits", "Saved-image static view only; overlapping PCs decoded independently but listing/functions cannot represent every overlap; runtime code excluded; SPCdra p-code/stack/direct-page semantics unverified; C is not an adapter proof.");
        Files.writeString(Path.of(args[1]), new GsonBuilder().setPrettyPrinting().create().toJson(result));
        println("SPC_EVIDENCE decoded=" + decoded.size() + " mismatches=" + missing +
                " functions=" + functions.size());
    }
}
