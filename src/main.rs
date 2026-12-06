use std::path::Path;
use std::process::exit;

fn usage() -> ! {
    eprintln!("usage: qttc check <file.qtt>\n       qttc build <file.qtt> [-o out.c]");
    exit(2)
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.len() < 2 {
        usage();
    }
    let path = Path::new(&args[1]);
    if !path.exists() {
        eprintln!("error: cannot read {}", args[1]);
        exit(2);
    }
    let c = match qttc::compile_file(path) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("{}:{}", args[1], e);
            exit(1)
        }
    };
    match (args[0].as_str(), args.get(2).map(|s| s.as_str())) {
        ("check", None) => println!("ok: {}", args[1]),
        ("build", None) => print!("{}", c),
        ("build", Some("-o")) if args.len() == 4 => {
            std::fs::write(&args[3], c).unwrap_or_else(|e| {
                eprintln!("error: cannot write {}: {}", args[3], e);
                exit(2)
            });
        }
        _ => usage(),
    }
}
