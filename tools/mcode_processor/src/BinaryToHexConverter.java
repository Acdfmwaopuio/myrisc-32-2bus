import java.io.*;
import java.nio.file.*;
import java.util.*;

public class BinaryToHexConverter {
    public static void main(String[] args) {
        // 默认文件路径
        String inputFile = "/tmp/int_result.txt";
        String outputFile = "/tmp/hex_result.txt";
        
        // 解析命令行参数
        for (String arg : args) {
            if (arg.startsWith("--input=")) {
                inputFile = arg.substring(8);
            } else if (arg.startsWith("--output=")) {
                outputFile = arg.substring(9);
            } else if (arg.equals("--help") || arg.equals("-h")) {
                showHelp();
                return;
            }
        }
        
        try {
            // 读取输入文件
            List<String> lines = Files.readAllLines(Paths.get(inputFile));
            
            // 处理每行并写入结果
            try (BufferedWriter writer = Files.newBufferedWriter(Paths.get(outputFile))) {
                for (String line : lines) {
                    line = line.trim();
                    if (line.isEmpty()) continue;
                    
                    // 将行中的数字转换为32位二进制数
                    long binaryValue = 0;
                    String[] numbers = line.split("\\s+");
                    
                    for (String numStr : numbers) {
                        numStr = numStr.trim();
                        if (!numStr.isEmpty()) {
                            try {
                                int bitPos = Integer.parseInt(numStr);
                                if (bitPos >= 0 && bitPos < 32) {
                                    binaryValue |= (1L << bitPos);
                                } else {
                                    System.err.println("警告: 位位置 " + bitPos + " 超出32位范围，已忽略");
                                }
                            } catch (NumberFormatException e) {
                                System.err.println("警告: 无效的数字 '" + numStr + "'，已忽略");
                            }
                        }
                    }
                    
                    // 转换为8位十六进制（32位 = 8个十六进制数字）
                    String hexValue = String.format("%08X", binaryValue);
                    
                    writer.write(hexValue);
                    writer.newLine();
                }
            }
            
            System.out.println("转换完成，结果已写入 " + outputFile);
            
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
        System.out.println("二进制位到十六进制转换工具");
        System.out.println();
        System.out.println("用法: java BinaryToHexConverter [选项]");
        System.out.println();
        System.out.println("选项:");
        System.out.println("  --input=文件路径    指定输入文件路径（默认: /tmp/int_result.txt）");
        System.out.println("  --output=文件路径   指定输出文件路径（默认: /tmp/hex_result.txt）");
        System.out.println("  --help, -h          显示此帮助信息");
        System.out.println();
        System.out.println("功能:");
        System.out.println("  读取包含位位置数字的文件，将指定位置置1，");
        System.out.println("  生成对应的32位十六进制表示（8位hex）");
        System.out.println();
        System.out.println("示例:");
        System.out.println("  输入: 1 2     -> 二进制: ...0110 -> 十六进制: 00000006");
        System.out.println("  输入: 3 4     -> 二进制: ...11000 -> 十六进制: 00000018");
        System.out.println();
        System.out.println("  java BinaryToHexConverter --input=input.txt --output=output.txt");
    }
}
