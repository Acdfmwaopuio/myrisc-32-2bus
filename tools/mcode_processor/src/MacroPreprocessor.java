import java.io.*;
import java.nio.file.*;
import java.util.*;
public class MacroPreprocessor {
    // 存储宏定义的Map
    private static final Map<String, String> macros = new HashMap<>();
    public static void main(String[] args) {
        // 默认文件路径
        String macroFile = "/tmp/macro_def.txt";
        String inputFile = "/tmp/input.txt";
        String outputFile = "/tmp/processed.txt";
        // 解析命令行参数
        for (String arg : args) {
            if (arg.startsWith("--macro=")) {
                macroFile = arg.substring(8);
            } else if (arg.startsWith("--input=")) {
                inputFile = arg.substring(8);
            } else if (arg.startsWith("--output=")) {
                outputFile = arg.substring(9);
            } else if (arg.equals("--help") || arg.equals("-h")) {
                showHelp();
                return;
            }
        }
        try {
            // 1. 读取主宏文件（支持递归 include）
            parseMacroFile(Paths.get(macroFile));
            // 2. 读取输入文件并进行宏展开
            List<String> inputLines = Files.readAllLines(Paths.get(inputFile));
            // 3. 处理并写入结果
            try (BufferedWriter writer = Files.newBufferedWriter(Paths.get(outputFile))) {
                for (String line : inputLines) {
                    String processedLine = expandMacros(line, macros);
                    writer.write(processedLine);
                    writer.newLine();
                }
            }
            System.out.println("宏展开完成，结果已写入 " + outputFile);
        } catch (IOException e) {
            System.err.println("文件处理错误: " + e.getMessage());
            e.printStackTrace();
        } catch (Exception e) {
            System.err.println("处理错误: " + e.getMessage());
            e.printStackTrace();
        }
    }

    /**
     * 解析宏文件，支持 #include 和 #define
     */
    private static void parseMacroFile(Path filePath) throws IOException {
        System.out.println("正在处理宏文件: " + filePath.toAbsolutePath());
        List<String> lines = Files.readAllLines(filePath);
        Path parentDir = filePath.getParent(); // 用于相对路径 include
        for (String line : lines) {
            // 去除行尾和整行注释
            line = removeComment(line).trim();
            if (line.isEmpty() || !line.startsWith("#")) continue;
            if (line.startsWith("#define")) {
                parseDefine(line);
            } else if (line.startsWith("#include")) {
                parseInclude(line, parentDir);
            }
            // 忽略其他 # 指令（如 #if, #endif 等）
        }
    }

    /**
     * 去除行尾的 // 注释
     */
    private static String removeComment(String line) {
        int commentStart = line.indexOf("//");
        if (commentStart != -1) {
            return line.substring(0, commentStart).trim();
        }
        return line;
    }

    /**
     * 解析 #define 行
     */
    private static void parseDefine(String line) {
        String content = line.substring(7).trim();
        int firstSpace = content.indexOf(' ');
        if (firstSpace == -1) return;
        String key = content.substring(0, firstSpace);
        String value = content.substring(firstSpace + 1).trim();
        // 移除值两端的引号（如果有）
        if (value.startsWith("\"") && value.endsWith("\"")) {
            value = value.substring(1, value.length() - 1);
        }
        macros.put(key, value);
    }

    /**
     * 解析 #include "file" 行
     */
    private static void parseInclude(String line, Path parentDir) throws IOException {
        String includePattern = "\"";
        int startQuote = line.indexOf(includePattern);
        if (startQuote == -1) return;
        startQuote += includePattern.length();
        int endQuote = line.indexOf(includePattern, startQuote);
        if (endQuote == -1) return;
        String includeFileName = line.substring(startQuote, endQuote).trim();
        Path includePath = parentDir != null ? parentDir.resolve(includeFileName) : Paths.get(includeFileName);
        if (Files.exists(includePath) && Files.isRegularFile(includePath)) {
            parseMacroFile(includePath); // 递归处理包含的文件
        } else {
            System.err.println("警告: 无法找到包含文件: " + includePath);
        }
    }

    /**
     * 递归展开行中的所有宏，格式为 `key`
     */
    private static String expandMacros(String line, Map<String, String> macros) {
        boolean changed = true;
        String result = line;
        while (changed) {
            changed = false;
            StringBuilder newResult = new StringBuilder();
            int i = 0;
            while (i < result.length()) {
                if (result.charAt(i) == '`') {
                    int start = i + 1; // 跳过第一个 `
                    int end = result.indexOf('`', start); // 查找配对的 `
                    if (end != -1) {
                        String macroName = result.substring(start, end);
                        String macroValue = macros.get(macroName);
                        if (macroValue != null) {
                            newResult.append(macroValue);
                            i = end + 1; // 跳过整个 `macroName`
                            changed = true;
                        } else {
                            // 宏未定义，保留原样
                            newResult.append('`').append(macroName).append('`');
                            i = end + 1;
                        }
                    } else {
                        // 没有闭合的 `，保留原样
                        newResult.append('`');
                        i++;
                    }
                } else {
                    newResult.append(result.charAt(i));
                    i++;
                }
            }
            result = newResult.toString();
        }
        return result;
    }

    /**
     * 显示帮助信息
     */
    private static void showHelp() {
        System.out.println("宏预处理器");
        System.out.println();
        System.out.println("用法: java MacroPreprocessor [选项]");
        System.out.println();
        System.out.println("选项:");
        System.out.println("  --macro=文件路径    指定宏定义文件路径（默认: /tmp/macro_def.txt）");
        System.out.println("  --input=文件路径    指定输入文件路径（默认: /tmp/input.txt）");
        System.out.println("  --output=文件路径   指定输出文件路径（默认: /tmp/processed.txt）");
        System.out.println("  --help, -h          显示此帮助信息");
        System.out.println();
        System.out.println("宏定义格式:");
        System.out.println("  #define 宏名 \"展开内容\"");
        System.out.println("  #include \"其他宏文件.h\"");
        System.out.println();
        System.out.println("使用方法:");
        System.out.println("  在输入文件中使用 `宏名` 来引用宏（前后各一个反引号）");
        System.out.println("  程序会递归展开所有宏引用");
        System.out.println();
        System.out.println("支持特性:");
        System.out.println("  - 支持 #include 递归包含宏文件");
        System.out.println("  - 支持行尾注释 //");
        System.out.println("  - 宏引用格式为 `key`，更清晰明确");
        System.out.println();
        System.out.println("示例:");
        System.out.println("  宏定义: #define dis \"dbus_in_sw\" //comment");
        System.out.println("  输入: Hello `dis`");
        System.out.println("  输出: Hello dbus_in_sw");
        System.out.println();
        System.out.println("  java MacroPreprocessor --macro=macros.txt --input=src.txt --output=out.txt");
    }
}
