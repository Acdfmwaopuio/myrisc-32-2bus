import java.io.*;
import java.nio.file.*;
import java.util.*;

public class MicrocodeCompiler {
    // 工具名称常量
    private static final String MACRO_PREPROCESSOR = "./macro_preprocessor";
    private static final String STRING_MAPPER = "./string_mapper";
    private static final String BINARY_GENERATOR = "./binary_generator";
    
    public static void main(String[] args) {
        if (args.length == 0 || args[0].equals("--help") || args[0].equals("-h")) {
            showHelp();
            return;
        }
        
        try {
            // 解析主命令行参数
            String macroFile = null;
            String ruleFile = null;
            String inputFile = null;
            String outputFile = "a.out";
            boolean keepTemp = false;
            
            List<String> processedArgs = new ArrayList<>();
            for (int i = 0; i < args.length; i++) {
                String arg = args[i];
                if (arg.startsWith("-D")) {
                    // 宏定义传递给预处理器
                    processedArgs.add(arg);
                } else if (arg.startsWith("-I")) {
                    // 包含路径等
                    processedArgs.add(arg);
                } else if (arg.startsWith("-o")) {
                    if (i + 1 < args.length) {
                        outputFile = args[++i];
                    } else {
                        System.err.println("错误: -o 选项需要指定输出文件");
                        return;
                    }
                } else if ("--keep-temp".equals(arg)) {
                    keepTemp = true;
                } else if (arg.startsWith("--macro=")) {
                    macroFile = arg.substring(8);
                } else if (arg.startsWith("--rule=")) {
                    ruleFile = arg.substring(7);
                } else if (arg.startsWith("--")) {
                    System.err.println("错误: 未知选项 " + arg);
                    showHelp();
                    return;
                } else {
                    // 作为输入文件
                    if (inputFile == null) {
                        inputFile = arg;
                    } else {
                        System.err.println("错误: 只能指定一个输入文件");
                        return;
                    }
                }
            }
            
            if (inputFile == null) {
                System.err.println("错误: 未指定输入文件");
                showHelp();
                return;
            }
            
            // 临时文件名
            String baseName = getBaseName(inputFile);
            String tempMacroOutput = baseName + "_macro.tmp";
            String tempMapOutput = baseName + "_map.tmp";
            
            try {
                // 阶段1: 宏预处理
                System.out.println("[1/3] 宏预处理...");
                String macroCmd = buildMacroCommand(inputFile, tempMacroOutput, macroFile, processedArgs);
                if (runCommand(macroCmd) != 0) {
                    throw new RuntimeException("宏预处理失败");
                }
                
                // 阶段2: 字符串映射
                System.out.println("[2/3] 符号映射...");
                String mapCmd = buildMapCommand(tempMacroOutput, tempMapOutput, ruleFile);
                if (runCommand(mapCmd) != 0) {
                    throw new RuntimeException("符号映射失败");
                }
                
                // 阶段3: 二进制生成
                System.out.println("[3/3] 生成机器码...");
                String binCmd = buildBinaryCommand(tempMapOutput, outputFile);
                if (runCommand(binCmd) != 0) {
                    throw new RuntimeException("二进制生成失败");
                }
                
                System.out.println("编译成功: " + outputFile);
                
            } finally {
                // 清理临时文件
                if (!keepTemp) {
                    deleteFile(tempMacroOutput);
                    deleteFile(tempMapOutput);
                }
            }
            
        } catch (Exception e) {
            System.err.println("编译失败: " + e.getMessage());
            e.printStackTrace();
        }
    }
    
    /**
     * 构建宏预处理器命令
     */
    private static String buildMacroCommand(String input, String output, String macroFile, List<String> extraArgs) {
        StringBuilder cmd = new StringBuilder();
        cmd.append(MACRO_PREPROCESSOR);
        cmd.append(" --input=").append(input);
        cmd.append(" --output=").append(output);
        if (macroFile != null) {
            cmd.append(" --macro=").append(macroFile);
        }
        // 添加额外的-D参数
        for (String arg : extraArgs) {
            if (arg.startsWith("-D")) {
                cmd.append(" ").append(arg);
            }
        }
        return cmd.toString();
    }
    
    /**
     * 构建字符串映射器命令
     */
    private static String buildMapCommand(String input, String output, String ruleFile) {
        StringBuilder cmd = new StringBuilder();
        cmd.append(STRING_MAPPER);
        cmd.append(" --src=").append(input);
        cmd.append(" --output=").append(output);
        if (ruleFile != null) {
            cmd.append(" --rule=").append(ruleFile);
        }
        return cmd.toString();
    }
    
    /**
     * 构建二进制生成器命令
     */
    private static String buildBinaryCommand(String input, String output) {
        StringBuilder cmd = new StringBuilder();
        cmd.append(BINARY_GENERATOR);
        cmd.append(" --input=").append(input);
        cmd.append(" --output=").append(output);
        return cmd.toString();
    }
    
    /**
     * 执行系统命令
     */
    private static int runCommand(String command) throws IOException, InterruptedException {
        System.out.println("执行: " + command);
        
        ProcessBuilder pb = new ProcessBuilder("sh", "-c", command);
        pb.inheritIO(); // 将子进程的输出/错误继承到当前进程
        
        Process process = pb.start();
        return process.waitFor();
    }
    
    /**
     * 获取文件基础名称（不含扩展名）
     */
    private static String getBaseName(String filename) {
        int lastDot = filename.lastIndexOf('.');
        if (lastDot > 0) {
            return filename.substring(0, lastDot);
        }
        return filename;
    }
    
    /**
     * 删除文件
     */
    private static void deleteFile(String filename) {
        try {
            Files.deleteIfExists(Paths.get(filename));
        } catch (IOException e) {
            System.err.println("警告: 无法删除临时文件 " + filename);
        }
    }
    
    /**
     * 显示帮助信息
     */
    private static void showHelp() {
        System.out.println("微码编译器 - 将符号化微码编译为32位十六进制机器码");
        System.out.println();
        System.out.println("用法: microcode-cc [选项] 输入文件");
        System.out.println();
        System.out.println("主要选项:");
        System.out.println("  -o <文件>           指定输出文件 (默认: a.out)");
        System.out.println("  --macro=<文件>      指定宏定义文件 (默认: 使用内置或默认路径)");
        System.out.println("  --rule=<文件>       指定符号映射规则文件");
        System.out.println("  --keep-temp         保留临时文件用于调试");
        System.out.println("  -D<宏>[=<值>]       定义宏 (传递给预处理器)");
        System.out.println("  -I<目录>            添加包含目录 (传递给预处理器)");
        System.out.println("  -h, --help          显示此帮助信息");
        System.out.println();
        System.out.println("编译流程:");
        System.out.println("  1. 宏预处理 -> 2. 符号映射 -> 3. 二进制生成");
        System.out.println();
        System.out.println("示例:");
        System.out.println("  microcode-cc microcode.txt");
        System.out.println("  microcode-cc -o output.hex --rule=ctrl_map.txt microcode.txt");
        System.out.println("  microcode-cc -DDEBUG --macro=macros.def --keep-temp code.txt");
        System.out.println();
        System.out.println("注意: 此工具链调用同目录下的:");
        System.out.println("  - " + MACRO_PREPROCESSOR);
        System.out.println("  - " + STRING_MAPPER);
        System.out.println("  - " + BINARY_GENERATOR);
        System.out.println("  请确保这些可执行文件存在且有执行权限。");
    }
}