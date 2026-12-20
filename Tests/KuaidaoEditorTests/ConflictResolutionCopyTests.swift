import Testing
@testable import KuaidaoEditor

// Regression: 冲突窗口没有说明哪个选择最安全，也没有说明三个操作的后果。
// Found by /qa on 2026-08-13.
// Report: .gstack/qa-reports/qa-report-kuaidao-conflict-copy-2026-08-13.md
@Suite("冲突处理文案")
struct ConflictResolutionCopyTests {
    @Test("说明冲突来源且明确已暂停保存")
    func explainsCauseAndCurrentSafetyState() {
        #expect(ConflictResolutionCopy.title == "发现两个不同版本")
        #expect(
            ConflictResolutionCopy.summary(filename: "稿件.md")
                == "磁盘上的「稿件.md」和你在猫头鹰编辑器里的稿件不同。"
        )
        #expect(ConflictResolutionCopy.cause.contains("其他程序修改"))
        #expect(ConflictResolutionCopy.cause.contains("恢复"))
        #expect(ConflictResolutionCopy.safetyStatus == "猫头鹰编辑器已暂停保存，没有覆盖磁盘文件。")
    }

    @Test("差异图例准确区分磁盘与当前稿")
    func labelsDiffSidesAccurately() {
        #expect(ConflictResolutionCopy.diskOnlyLegend == "− 红色：仅磁盘版本有")
        #expect(ConflictResolutionCopy.currentOnlyLegend == "+ 绿色：仅我的稿件有")
        #expect(ConflictResolutionCopy.unchangedLegend.contains("两边相同"))
    }

    @Test("保留两份是明确推荐的最安全选择")
    func keepBothIsTheRecommendedSafeChoice() {
        let choice = ConflictResolutionChoice.keepBoth

        #expect(choice.isRecommended)
        #expect(!choice.isDestructive)
        #expect(choice.title == "保留两个版本（推荐）")
        #expect(choice.buttonTitle == "保留两个版本…")
        #expect(
            choice.consequence
                == "把我的稿件另存为新文件，再在当前标签载入磁盘版本；不会覆盖已有文件。"
        )
        #expect(ConflictResolutionCopy.decisionHint.contains("最安全"))
        #expect(ConflictResolutionCopy.decisionHint.contains("才能继续"))
    }

    @Test("使用磁盘版本前说明当前稿的去向")
    func useDiskExplainsVersionHistoryConsequence() {
        let choice = ConflictResolutionChoice.useDisk

        #expect(!choice.isRecommended)
        #expect(!choice.isDestructive)
        #expect(choice.buttonTitle == "使用磁盘版本")
        #expect(choice.consequence.contains("我的稿件会先存入版本历史"))
        #expect(choice.consequence.contains("磁盘文件不变"))
    }

    @Test("覆盖磁盘是危险选择且要求二次文件名确认")
    func overwriteExplainsDangerAndSecondConfirmation() {
        let choice = ConflictResolutionChoice.overwriteDisk

        #expect(!choice.isRecommended)
        #expect(choice.isDestructive)
        #expect(choice.title == "用我的稿件替换磁盘文件")
        #expect(choice.buttonTitle == "继续覆盖…")
        #expect(choice.consequence.contains("磁盘版本会先存入版本历史"))
        #expect(choice.consequence.contains("输入完整文件名确认"))
        #expect(
            ConflictResolutionCopy.overwriteConfirmation(filename: "稿件.md")
                == "你的稿件将替换磁盘上的「稿件.md」。磁盘版本会先存入版本历史。"
        )
    }
}
