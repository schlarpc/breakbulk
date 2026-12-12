fn main() {
    println!("a {}", shared::features());
}

#[cfg(test)]
mod tests {
    #[test]
    fn features() {
        println!("a-test {}", shared::features());
    }
}
