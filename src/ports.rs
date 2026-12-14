use crate::model::{TerminateResult, json_escape};
use crate::scanner::{app_name, outer_app_path, process_path};
use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write;
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};

const SIGKILL: i32 = 9;
const SIGTERM: i32 = 15;

unsafe extern "C" {
    fn kill(pid: i32, signal: i32) -> i32;
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct RawListener {
    pub pid: i32,
    pub command: String,
    pub port: u16,
    pub addresses: Vec<String>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PortUsage {
    pub id: String,
    pub port: u16,
    pub pid: i32,
    pub process_name: String,
    pub executable_path: String,
    pub bundle_path: String,
    pub addresses: Vec<String>,
    pub protected: bool,
}

fn endpoint_parts(endpoint: &str) -> Option<(String, u16)> {
    let (address, port) = endpoint.rsplit_once(':')?;
    let port = port.parse::<u16>().ok()?;
    Some((address.to_owned(), port))
}

pub fn parse_lsof_output(output: &str) -> Vec<RawListener> {
    let mut current_pid = None;
    let mut current_command = String::new();
    let mut grouped: BTreeMap<(i32, u16), (String, BTreeSet<String>)> = BTreeMap::new();

    for line in output.lines() {
        let mut characters = line.chars();
        let Some(field) = characters.next() else {
            continue;
        };
        let value = characters.as_str();
        match field {
            'p' => {
                current_pid = value.parse::<i32>().ok();
                current_command.clear();
            }
            'c' => current_command = value.to_owned(),
            'n' => {
                let (Some(pid), Some((address, port))) = (current_pid, endpoint_parts(value))
                else {
                    continue;
                };
                let entry = grouped
                    .entry((pid, port))
                    .or_insert_with(|| (current_command.clone(), BTreeSet::new()));
                if entry.0.is_empty() && !current_command.is_empty() {
                    entry.0.clone_from(&current_command);
                }
                entry.1.insert(address);
            }
            _ => {}
        }
    }

    grouped
        .into_iter()
        .map(|((pid, port), (command, addresses))| RawListener {
            pid,
            command,
            port,
            addresses: addresses.into_iter().collect(),
        })
        .collect()
}

fn sort_listeners(listeners: &mut [PortUsage]) {
    listeners.sort_by(|left, right| {
        left.port
            .cmp(&right.port)
            .then_with(|| left.pid.cmp(&right.pid))
    });
}

fn is_protected_process(pid: i32, executable_path: &str) -> bool {
    pid <= 1
        || pid == std::process::id() as i32
        || executable_path.starts_with("/System/")
        || executable_path.starts_with("/usr/bin/")
        || executable_path.starts_with("/usr/libexec/")
        || executable_path.starts_with("/usr/sbin/")
        || executable_path.starts_with("/bin/")
        || executable_path.starts_with("/sbin/")
}

pub fn scan_listeners() -> Result<Vec<PortUsage>, String> {
    let output = Command::new("/usr/sbin/lsof")
        .args(["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"])
        .output()
        .map_err(|error| format!("无法运行 lsof：{error}"))?;
    if !output.status.success() && output.stdout.is_empty() {
        let detail = String::from_utf8_lossy(&output.stderr).trim().to_owned();
        return Err(if detail.is_empty() {
            "lsof 未能读取监听端口".to_owned()
        } else {
            format!("lsof 读取失败：{detail}")
        });
    }

    let current_pid = std::process::id() as i32;
    let stdout = String::from_utf8_lossy(&output.stdout);
    let mut listeners = Vec::new();
    for raw in parse_lsof_output(&stdout) {
        if raw.pid <= 0 || raw.pid == current_pid {
            continue;
        }
        let executable_path = process_path(raw.pid).unwrap_or_default();
        let bundle_path = outer_app_path(&executable_path).unwrap_or_default();
        let process_name = if bundle_path.is_empty() {
            raw.command.clone()
        } else {
            app_name(&bundle_path)
        };
        listeners.push(PortUsage {
            id: format!("{}:{}", raw.pid, raw.port),
            port: raw.port,
            pid: raw.pid,
            process_name,
            protected: is_protected_process(raw.pid, &executable_path),
            executable_path,
            bundle_path,
            addresses: raw.addresses,
        });
    }
    sort_listeners(&mut listeners);
    Ok(listeners)
}

pub fn port_snapshot_json(result: Result<Vec<PortUsage>, String>) -> String {
    let generated_at = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |duration| duration.as_secs());
    let (items, error) = match result {
        Ok(items) => (items, None),
        Err(error) => (Vec::new(), Some(error)),
    };
    let process_count = items
        .iter()
        .map(|item| item.pid)
        .collect::<BTreeSet<_>>()
        .len();
    let lowest_port = items.iter().map(|item| item.port).min().unwrap_or(0);

    let mut json = String::with_capacity(256 + items.len() * 220);
    let _ = write!(
        json,
        "{{\"generatedAt\":{generated_at},\"listenerCount\":{},\
         \"processCount\":{process_count},\"lowestPort\":{lowest_port}",
        items.len()
    );
    if let Some(error) = error {
        let _ = write!(json, ",\"error\":\"{}\"", json_escape(&error));
    }
    json.push_str(",\"items\":[");
    for (index, item) in items.iter().enumerate() {
        if index > 0 {
            json.push(',');
        }
        let _ = write!(
            json,
            "{{\"id\":\"{}\",\"port\":{},\"pid\":{},\"processName\":\"{}\",\
             \"executablePath\":\"{}\",\"bundlePath\":\"{}\",\"address\":\"{}\",\
             \"protected\":{}}}",
            json_escape(&item.id),
            item.port,
            item.pid,
            json_escape(&item.process_name),
            json_escape(&item.executable_path),
            json_escape(&item.bundle_path),
            json_escape(&item.addresses.join(", ")),
            item.protected,
        );
    }
    json.push_str("]}");
    json
}

pub fn terminate_listener(pid: i32, port: u16, force: bool) -> TerminateResult {
    let Ok(listeners) = scan_listeners() else {
        return TerminateResult::default();
    };
    let Some(listener) = listeners
        .into_iter()
        .find(|listener| listener.pid == pid && listener.port == port)
    else {
        return TerminateResult::default();
    };
    let mut result = TerminateResult {
        matched: 1,
        ..TerminateResult::default()
    };
    if listener.protected || pid == std::process::id() as i32 {
        result.failed = 1;
        return result;
    }
    let signal = if force { SIGKILL } else { SIGTERM };
    if unsafe { kill(pid, signal) } == 0 {
        result.signaled = 1;
    } else {
        result.failed = 1;
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::net::TcpListener;
    use std::process::{Child, Command};
    use std::thread;
    use std::time::Duration;

    struct ChildGuard(Child);

    impl Drop for ChildGuard {
        fn drop(&mut self) {
            if self.0.try_wait().ok().flatten().is_none() {
                let _ = self.0.kill();
                let _ = self.0.wait();
            }
        }
    }

    #[test]
    fn parses_and_deduplicates_ipv4_ipv6_listeners() {
        let output = "p42\ncnode\nf8\nn127.0.0.1:3000\nf9\nn[::1]:3000\n\
                      p84\ncpython3\nf4\nn*:8000\n";
        let listeners = parse_lsof_output(output);
        assert_eq!(listeners.len(), 2);
        assert_eq!(listeners[0].pid, 42);
        assert_eq!(listeners[0].port, 3000);
        assert_eq!(listeners[0].addresses, vec!["127.0.0.1", "[::1]"]);
        assert_eq!(listeners[1].command, "python3");
        assert_eq!(listeners[1].port, 8000);
    }

    #[test]
    fn sorts_listeners_by_port_then_pid() {
        let listener = |port, pid| PortUsage {
            id: format!("{pid}:{port}"),
            port,
            pid,
            process_name: "test".into(),
            executable_path: String::new(),
            bundle_path: String::new(),
            addresses: vec!["*".into()],
            protected: false,
        };
        let mut listeners = vec![
            listener(8000, 91),
            listener(3000, 84),
            listener(5000, 12),
            listener(3000, 42),
        ];

        sort_listeners(&mut listeners);

        let ordered = listeners
            .iter()
            .map(|item| (item.port, item.pid))
            .collect::<Vec<_>>();
        assert_eq!(
            ordered,
            vec![(3000, 42), (3000, 84), (5000, 12), (8000, 91)]
        );
    }

    #[test]
    fn snapshot_contains_counts_and_escaped_fields() {
        let snapshot = port_snapshot_json(Ok(vec![PortUsage {
            id: "42:5000".into(),
            port: 5000,
            pid: 42,
            process_name: "node\"dev".into(),
            executable_path: "/opt/homebrew/bin/node".into(),
            bundle_path: String::new(),
            addresses: vec!["127.0.0.1".into(), "[::1]".into()],
            protected: false,
        }]));
        assert!(snapshot.contains("\"listenerCount\":1"));
        assert!(snapshot.contains("\"processCount\":1"));
        assert!(snapshot.contains("\"lowestPort\":5000"));
        assert!(!snapshot.contains("development"));
        assert!(snapshot.contains("\"processName\":\"node\\\"dev\""));
        assert!(snapshot.contains("\"address\":\"127.0.0.1, [::1]\""));
    }

    #[test]
    fn terminates_only_the_process_still_owning_the_port() {
        let test_root =
            std::env::temp_dir().join(format!("memory-sentry-port-test-{}", std::process::id()));
        let source_path = test_root.join("listener.c");
        let executable_path = test_root.join("listener");
        fs::create_dir_all(&test_root).unwrap();
        fs::write(
            &source_path,
            r#"
#include <arpa/inet.h>
#include <netinet/in.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc != 2) return 1;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in address = {0};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons((unsigned short)atoi(argv[1]));
    if (bind(fd, (struct sockaddr *)&address, sizeof(address)) != 0) return 2;
    if (listen(fd, 4) != 0) return 3;
    sleep(30);
    return 0;
}
"#,
        )
        .unwrap();
        let compile_status = Command::new("/usr/bin/clang")
            .arg(&source_path)
            .arg("-o")
            .arg(&executable_path)
            .status()
            .unwrap();
        assert!(compile_status.success());

        let reservation = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let port = reservation.local_addr().unwrap().port();
        drop(reservation);
        let mut child = ChildGuard(
            Command::new(&executable_path)
                .arg(port.to_string())
                .spawn()
                .unwrap(),
        );
        let pid = child.0.id() as i32;

        let mut found = false;
        // macOS can briefly lag before a newly opened socket appears in lsof,
        // especially while the full test suite is starting several processes.
        for _ in 0..100 {
            assert!(
                child.0.try_wait().unwrap().is_none(),
                "temporary listener exited before it was visible to lsof"
            );
            if scan_listeners()
                .unwrap()
                .iter()
                .any(|listener| listener.pid == pid && listener.port == port)
            {
                found = true;
                break;
            }
            thread::sleep(Duration::from_millis(50));
        }
        assert!(found, "temporary listener was not visible to lsof");

        let wrong_port = port.wrapping_add(1);
        assert_eq!(
            terminate_listener(pid, wrong_port, false),
            TerminateResult::default()
        );
        assert!(child.0.try_wait().unwrap().is_none());

        let result = terminate_listener(pid, port, false);
        assert_eq!(result.matched, 1);
        assert_eq!(result.signaled, 1);
        assert_eq!(result.failed, 0);
        let status = child.0.wait().unwrap();
        assert!(!status.success());
        fs::remove_dir_all(&test_root).unwrap();
    }
}
