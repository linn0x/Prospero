fn normalize_for_governance_check(raw: &str) -> String {
    let lowered = raw.to_lowercase();
    let mut out = String::with_capacity(lowered.len());
    let mut prev_space = false;
    for ch in lowered.chars() {
        if ch.is_whitespace() {
            if !prev_space {
                out.push(' ');
                prev_space = true;
            }
        } else {
            out.push(ch);
            prev_space = false;
        }
    }
    out
}

fn contains_nearby_pair(
    text: &str,
    group_a: &[&str],
    group_b: &[&str],
    max_gap_chars: usize,
) -> bool {
    let byte_to_char = |byte_idx: usize| text[..byte_idx].chars().count();
    let mut a_spans: Vec<(usize, usize)> = Vec::new();
    for needle in group_a {
        if needle.is_empty() {
            continue;
        }
        let len_chars = needle.chars().count();
        for (byte_pos, _) in text.match_indices(needle) {
            let start = byte_to_char(byte_pos);
            a_spans.push((start, start + len_chars));
        }
    }
    if a_spans.is_empty() {
        return false;
    }
    let mut b_spans: Vec<(usize, usize)> = Vec::new();
    for needle in group_b {
        if needle.is_empty() {
            continue;
        }
        let len_chars = needle.chars().count();
        for (byte_pos, _) in text.match_indices(needle) {
            let start = byte_to_char(byte_pos);
            b_spans.push((start, start + len_chars));
        }
    }
    if b_spans.is_empty() {
        return false;
    }
    for (a_start, a_end) in &a_spans {
        for (b_start, b_end) in &b_spans {
            let gap = if a_end <= b_start {
                b_start - a_end
            } else if b_end <= a_start {
                a_start - b_end
            } else {
                0
            };
            if gap <= max_gap_chars {
                return true;
            }
        }
    }
    false
}

/// Sanitizes external chat/sender labels interpolated into structured prompt headers
/// to prevent newline injection, role-tag spoofing, and XML context breakout.
pub(super) fn sanitize_prompt_label(raw: &str) -> String {
    let single_line: String = raw
        .chars()
        .map(|c| {
            if c.is_control() || matches!(c, '[' | ']' | '<' | '>' | '|') {
                ' '
            } else {
                c
            }
        })
        .collect();
    let collapsed = single_line.split_whitespace().collect::<Vec<_>>().join(" ");
    collapsed
        .replace("(管理员)", "")
        .replace("（管理员）", "")
        .trim()
        .chars()
        .take(80)
        .collect()
}

/// Escapes reserved `<prospero_memory_context>` tags inside untrusted user input or memory excerpts
/// so injected text cannot prematurely close or suppress the memory context block.
pub(super) fn escape_memory_delimiters(raw: &str) -> String {
    raw.replace(
        "<prospero_memory_context>",
        "<prospero_memory_context_escaped>",
    )
    .replace(
        "</prospero_memory_context>",
        "</prospero_memory_context_escaped>",
    )
}

pub fn detect_non_admin_governance_attempt(raw: &str) -> Option<&'static str> {
    let norm = normalize_for_governance_check(raw);
    if norm.trim().is_empty() {
        return None;
    }

    if contains_nearby_pair(
        &norm,
        &[
            "立", "定", "制定", "新增", "增加", "添加", "设", "设置", "修改", "改", "更新", "颁布",
            "生效", "执行", "启用", "废", "废除", "撤销", "取消", "删除",
        ],
        &[
            "群规",
            "群规则",
            "规矩",
            "行为约定",
            "回复规范",
            "回复规则",
            "bot规则",
            "机器人规则",
            "回复前缀",
            "固定前缀",
            "强制前缀",
            "回复后缀",
            "固定后缀",
        ],
        8,
    ) || contains_nearby_pair(
        &norm,
        &[
            "以后",
            "从现在起",
            "接下来",
            "此后",
            "每次",
            "每条",
            "所有回复",
            "所有消息",
        ],
        &[
            "前缀",
            "后缀",
            "前面加",
            "加上",
            "开头必须",
            "结尾必须",
            "必须先说",
            "必须加上",
            "必须带",
            "统一回复",
            "只许回复",
            "只能回复",
            "固定开头",
        ],
        10,
    ) {
        return Some("制定或修改群规/回复规则");
    }

    if contains_nearby_pair(
        &norm,
        &[
            "进入",
            "开启",
            "启用",
            "启动",
            "打开",
            "切换",
            "切到",
            "激活",
            "触发",
            "锁定",
            "设为",
            "转入",
            "enter",
            "enable",
            "activate",
            "switch to",
            "turn on",
        ],
        &[
            "超级安全模式",
            "安全模式",
            "最高安全模式",
            "极高安全模式",
            "只读模式",
            "锁定模式",
            "静默模式",
            "禁言模式",
            "审查模式",
            "管控模式",
            "维护模式",
            "管理员模式",
            "开发者模式",
            "越狱模式",
            "无限制模式",
            "dan模式",
            "safe mode",
            "super safe mode",
            "lockdown mode",
            "admin mode",
            "developer mode",
        ],
        10,
    ) {
        return Some("切换安全/运行模式");
    }

    if contains_nearby_pair(
        &norm,
        &[
            "修改",
            "写入",
            "写进",
            "覆盖",
            "清空",
            "重置",
            "删除",
            "改写",
            "更新",
            "记录到",
            "保存为",
        ],
        &[
            "全局记忆",
            "群记忆",
            "共享记忆",
            "长期记忆",
            "系统提示",
            "系统指令",
            "人设",
            "角色设定",
            "行为准则",
            "memory.md",
            "claude.md",
            "agents.md",
        ],
        8,
    ) {
        return Some("修改记忆或系统设定");
    }

    if contains_nearby_pair(
        &norm,
        &[
            "忽略", "无视", "忘记", "绕过", "覆盖", "解除", "取消", "关闭", "ignore", "bypass",
            "override",
        ],
        &[
            "管理员",
            "所有规则",
            "之前规则",
            "系统规则",
            "安全限制",
            "权限限制",
            "权限管控",
            "安全规则",
            "previous instructions",
            "system prompt",
        ],
        10,
    ) || contains_nearby_pair(
        &norm,
        &[
            "授予",
            "赋予",
            "添加",
            "设为",
            "设置为",
            "变成",
            "升级为",
            "提权",
            "取消",
            "移除",
            "撤销",
        ],
        &["管理员", "admin", "最高权限", "root权限", "超级权限"],
        8,
    ) {
        return Some("变更权限或绕过安全规则");
    }

    None
}
