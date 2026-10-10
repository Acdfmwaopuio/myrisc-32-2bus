import java.io.*;
import java.nio.file.*;
import java.util.*;

public class StringToIntMapper {
    public static void main(String[] args) {
        // 默认文件路径
        String srcFilePath = "/tmp/str_src.txt";
        String mapFilePath = "/tmp/str_int_map.txt";
        String resultFilePath = "/tmp/int_result.txt";
        
        // 检查是否请求帮助
        for (String arg : args) {
            if ("--help".equals(arg) || "-h".equals(arg)) {
                showHelp();
                return;
            }
        }
        
        // 解析命令行参数
        for (String arg : args) {
            if (arg.startsWith("--")) {
                String[] parts = arg.split("=", 2);
                String key = parts[0];
                
                switch (key) {
                    case "--src":
                        if (parts.length == 2) {
                            srcFilePath = parts[1];
                        } else {
                            System.err.println("错误: --src 参数需要指定值，格式为 --src=文件路径");
                            showHelp();
                            return;
                        }
                        break;
                        
                    case "--rule":
                        if (parts.length == 2) {
                            mapFilePath = parts[1];
                        } else {
                            System.err.println("错误: --rule 参数需要指定值，格式为 --rule=文件路径");
                            showHelp();
                            return;
                        }
                        break;
                        
                    case "--output":
                        if (parts.length == 2) {
                            resultFilePath = parts[1];
                        } else {
                            System.err.println("错误: --output 参数需要指定值，格式为 --output=文件路径");
                            showHelp();
                            return;
                        }
                        break;
                        
                    default:
                        System.err.println("错误: 未知参数 " + key);
                        showHelp();
                        return;
                }
            }
        }
        
        // 存储映射关系的Map
        Map<String, String> strToIntMap = new HashMap<>();
        
        try {
            // 1. 读取映射文件并构建映射表
            List<String> mapLines = Files.readAllLines(Paths.get(mapFilePath));
            for (String line : mapLines) {
                line = line.trim();
                if (line.isEmpty()) continue;
                
                // 解析映射行，处理带引号的字符串
                int firstQuote = line.indexOf('"');
                int secondQuote = line.indexOf('"', firstQuote + 1);
                
                if (firstQuote != -1 && secondQuote != -1) {
                    String key = line.substring(firstQuote + 1, secondQuote);
                    String value = line.substring(secondQuote + 1).trim();
                    strToIntMap.put(key, value);
                }
            }
            
            // 2. 读取源文件
            List<String> srcLines = Files.readAllLines(Paths.get(srcFilePath));
            
            // 3. 处理每行内容并写入结果
            try (BufferedWriter writer = Files.newBufferedWriter(Paths.get(resultFilePath))) {
                for (String line : srcLines) {
                    // ⚠ 注释必须**先**去掉再切词。
                    //   否则注释里出现的信号名会被当成真实控制位：裸名字
                    //   （mctl_nrst、dtmp_we…）本来就在映射表里，而
                    //   MacroPreprocessor 连注释里的反引号宏也照展开 ——
                    //   两种都会凭空多出一个控制字。
                    //   症状是**静默的**：微码地址照旧、指令条数照旧，只有那
                    //   一个控制字多了几个 bit（2026-10-10 接 swctx 时踩到，
                    //   一个字的指令被编成了 3 个字）。
                    //   顺带支持行尾注释 —— mcode_packer.py 也是按 "//" 切的。
                    int cmt = line.indexOf("//");
                    if (cmt >= 0) line = line.substring(0, cmt);
                    line = line.trim();
                    if (line.isEmpty()) continue;
                    
                    // 按分号分割每行
                    String[] statements = line.split(";");
                    
                    for (String statement : statements) {
                        statement = statement.trim();
                        if (statement.isEmpty()) continue;
                        
                        // 按空格和&符号分割语句
                        String[] tokens = statement.split("[ &]+");
                        
                        StringBuilder resultStatement = new StringBuilder();
                        for (String token : tokens) {
                            token = token.trim();
                            if (!token.isEmpty()) {
                                String mappedValue = strToIntMap.get(token);
                                if (mappedValue != null) {
                                    if (resultStatement.length() > 0) {
                                        resultStatement.append(" ");
                                    }
                                    resultStatement.append(mappedValue);
                                }
                            }
                        }
                        
                        if (resultStatement.length() > 0) {
                            writer.write(resultStatement.toString());
                            writer.newLine();
                        }
                    }
                }
            }
            
            System.out.println("转换完成，结果已写入 " + resultFilePath);
            
        } catch (IOException e) {
            System.err.println("文件处理错误: " + e.getMessage());
            e.printStackTrace();
        } catch (Exception e) {
            System.err.println("处理错误: " + e.getMessage());
            e.printStackTrace();
        }
    }
    
    /**
     * 显示帮助信息
     */
    private static void showHelp() {
        System.out.println("字符串到整数映射转换工具");	
        System.out.println("格式要求如下");
	System.out.println("输入映射规则文件（--rule）每行包含一个用英文双引号包围的字符串后跟一个整数，以空格分隔。");
        System.out.println("输入源文件（--src）每行包含一个或多个字符串，字符串之间用空格和&符号连接，不同语句间用分号分隔。");
        System.out.println("输出文件（--output）将每个输入语句中的字符串替换为对应的整数，并用空格连接，每个语句占一行。");
        System.out.println("用法: java StringToIntMapper [选项]");
        System.out.println("选项:");
        System.out.println("  --src=文件路径      指定源文件路径（默认: /tmp/str_src.txt）");
        System.out.println("  --rule=文件路径     指定映射规则文件路径（默认: /tmp/str_int_map.txt）");
        System.out.println("  --output=文件路径   指定输出文件路径（默认: /tmp/int_result.txt）");
        System.out.println("  --help, -h          显示此帮助信息");
        System.out.println("示例:");
        System.out.println("  java StringToIntMapper");
        System.out.println("  java StringToIntMapper --src=input.txt --rule=mapping.txt --output=result.txt");
        System.out.println("  java StringToIntMapper --help");
    }
}
