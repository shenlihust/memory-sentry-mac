#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AppUsage {
    pub group_id: String,
    pub name: String,
    pub bundle_path: String,
    pub memory_bytes: u64,
    pub footprint_bytes: u64,
    pub process_count: usize,
    pub pids: Vec<i32>,
    pub protected: bool,
    pub current_application: bool,
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct TerminateResult {
    pub matched: usize,
    pub signaled: usize,
    pub failed: usize,
}

pub fn json_escape(value: &str) -> String {
    let mut escaped = String::with_capacity(value.len() + 8);
    for character in value.chars() {
        match character {
            '"' => escaped.push_str("\\\""),
            '\\' => escaped.push_str("\\\\"),
            '\n' => escaped.push_str("\\n"),
            '\r' => escaped.push_str("\\r"),
            '\t' => escaped.push_str("\\t"),
            '\u{08}' => escaped.push_str("\\b"),
            '\u{0c}' => escaped.push_str("\\f"),
            c if c <= '\u{1f}' => {
                use std::fmt::Write;
                let _ = write!(escaped, "\\u{:04x}", c as u32);
            }
            c => escaped.push(c),
        }
    }
    escaped
}

pub fn snapshot_json(apps: &[AppUsage]) -> String {
    use std::fmt::Write;
    use std::time::{SystemTime, UNIX_EPOCH};

    let mut sorted = apps.to_vec();
    sorted.sort_by(|left, right| {
        right
            .memory_bytes
            .cmp(&left.memory_bytes)
            .then_with(|| left.name.cmp(&right.name))
    });

    let total_bytes = sorted
        .iter()
        .fold(0_u64, |total, app| total.saturating_add(app.memory_bytes));
    let total_footprint_bytes = sorted.iter().fold(0_u64, |total, app| {
        total.saturating_add(app.footprint_bytes)
    });
    let generated_at = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |duration| duration.as_secs());

    let mut json = String::with_capacity(256 + sorted.len() * 180);
    let _ = write!(
        json,
        "{{\"generatedAt\":{generated_at},\"totalBytes\":{total_bytes},\
         \"totalFootprintBytes\":{total_footprint_bytes},\"items\":["
    );
    for (index, app) in sorted.iter().enumerate() {
        if index > 0 {
            json.push(',');
        }
        let _ = write!(
            json,
            "{{\"groupId\":\"{}\",\"name\":\"{}\",\"bundlePath\":\"{}\",\
             \"memoryBytes\":{},\"footprintBytes\":{},\"processCount\":{},\"protected\":{},\
             \"currentApplication\":{}}}",
            json_escape(&app.group_id),
            json_escape(&app.name),
            json_escape(&app.bundle_path),
            app.memory_bytes,
            app.footprint_bytes,
            app.process_count,
            app.protected,
            app.current_application,
        );
    }
    json.push_str("]}");
    json
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn escapes_names_for_json() {
        assert_eq!(json_escape("A\"B\n"), "A\\\"B\\n");
    }

    #[test]
    fn snapshot_is_sorted_and_contains_totals() {
        let apps = vec![
            AppUsage {
                group_id: "/Applications/Small.app".into(),
                name: "Small".into(),
                bundle_path: "/Applications/Small.app".into(),
                memory_bytes: 10,
                footprint_bytes: 100,
                process_count: 1,
                pids: vec![2],
                protected: false,
                current_application: false,
            },
            AppUsage {
                group_id: "/Applications/Big.app".into(),
                name: "Big".into(),
                bundle_path: "/Applications/Big.app".into(),
                memory_bytes: 30,
                footprint_bytes: 300,
                process_count: 2,
                pids: vec![3, 4],
                protected: false,
                current_application: true,
            },
        ];

        let json = snapshot_json(&apps);
        assert!(json.contains("\"totalBytes\":40"));
        assert!(json.contains("\"totalFootprintBytes\":400"));
        assert!(json.contains("\"footprintBytes\":300"));
        assert!(json.contains("\"currentApplication\":true"));
        assert!(json.find("\"name\":\"Big\"").unwrap() < json.find("\"name\":\"Small\"").unwrap());
    }
}
