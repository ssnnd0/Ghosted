use std::io::{self, Write};

pub fn line(msg: &str) -> io::Result<String> {
    print!("{msg}");
    io::stdout().flush()?;
    let mut s = String::new();
    io::stdin().read_line(&mut s)?;
    Ok(s.trim().to_string())
}

pub async fn line_async(msg: &'static str) -> io::Result<String> {
    tokio::task::spawn_blocking(move || line(msg))
        .await
        .map_err(io::Error::other)?
}

pub fn secret(msg: &str) -> io::Result<String> {
    print!("{msg}");
    io::stdout().flush()?;
    rpassword::read_password()
}

pub fn pause(msg: &str) {
    let _ = line(msg);
}
