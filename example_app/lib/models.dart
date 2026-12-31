class Item {
  const Item(this.name, this.price);

  final String name;
  final double price;

  static List<Item> samples() => const [
        Item('Cable', 40),
        Item('Charger', 120),
        Item('Case', 60),
      ];
}
