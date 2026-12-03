use std::{
    fs::File,
    io::{self, BufRead, BufReader},
    path::Path,
    time::Instant,
};

use serde::Deserialize;
use serde_json::Value;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Observation {
    operation: String,
    input: Value,
    expected: Value,
}

pub(crate) fn run(path: &Path, repeats: usize) -> io::Result<()> {
    const SERIES: usize = 5;
    if !(1..=100_000).contains(&repeats) {
        return Err(io::Error::other(
            "replay samples must be between 1 and 100000",
        ));
    }

    let mut cases = BufReader::new(File::open(path)?)
        .lines()
        .enumerate()
        .peekable();
    if cases.peek().is_none() {
        return Err(io::Error::other(
            "replay must contain at least one observation",
        ));
    }

    let mut samples = Vec::with_capacity(repeats);
    for (line, record) in cases {
        let observation: Observation = serde_json::from_str(&record?).map_err(io::Error::other)?;
        let input = serde_json::to_vec(&observation.input).map_err(io::Error::other)?;
        let decide = || nexbot_engine::decide_json(&observation.operation, &input);
        let verify = |actual: Option<Value>| {
            if actual.as_ref() == Some(&observation.expected) {
                Ok(())
            } else {
                Err(io::Error::other(format!(
                    "line {} ({}) expected {}, got {actual:?}",
                    line + 1,
                    observation.operation,
                    observation.expected,
                )))
            }
        };
        for series in 1..=SERIES {
            for _ in 0..repeats.min(250) {
                verify(decide())?;
            }
            samples.clear();
            for _ in 0..repeats {
                let started = Instant::now();
                let actual = decide();
                samples.push(started.elapsed().as_nanos());
                verify(actual)?;
            }
            samples.sort_unstable();
            let percentile = |percent: usize| samples[(repeats * percent).div_ceil(100) - 1];
            println!(
                "line={} operation={} series={} samples={} bytes={} p50_ns={} p95_ns={} p99_ns={} max_ns={}",
                line + 1,
                observation.operation,
                series,
                repeats,
                input.len(),
                percentile(50),
                percentile(95),
                percentile(99),
                percentile(100),
            );
        }
    }
    Ok(())
}
