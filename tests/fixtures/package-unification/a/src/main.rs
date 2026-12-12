fn main() {
    println!("a {} {}", base::name(), shared::features());
}

#[cfg(test)]
mod tests {
    #[test]
    fn features() {
        println!("a-test {}", shared::features());
    }
}
