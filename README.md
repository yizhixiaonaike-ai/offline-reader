# 奈芙阅读器（OfflineReader）

iOS / iPadOS 本地离线阅读器，SwiftUI 单文件实现（`ReaderApp.swift`）。

## 功能

- 本地导入书籍离线阅读，支持 EPUB、TXT、PDF 等格式解析
- 书架、阅读进度、书签与阅读统计
- 每本书独立的排版设置（字号、行距、边距、分页方式等）
- 主题与背景自定义
- 离线听书（系统语音合成）

## 构建

推送到 `main` 分支后，GitHub Actions 会自动用 XcodeGen 生成工程并构建未签名 IPA，
在 Actions 的构建产物（Artifacts）中下载 `OfflineReader-IPA`。

## 安装

下载 IPA 后，用全能签等签名工具配合自己的证书签名安装。
最低系统要求 iOS / iPadOS 17.0。

导入方式：书架右上角 + 选择本地文件（EPUB/TXT/PDF 等），或把书籍放入应用文件夹后点「从应用文件夹导入」，也支持从其他 App 用阅读器打开。
