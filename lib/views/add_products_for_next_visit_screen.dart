import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../app/app_constants.dart';
import '../app/app_text_styles.dart';
import '../widgets/liquid_glass_instruction_card.dart';
import 'cart_screen.dart';

enum PriceSortMode { none, lowToHigh, highToLow }

class AddProductsForNextVisitScreen extends StatefulWidget {
  final String userID;
  final String bookingID;
  final String visitDate;
  final String fetchCatalogUrl;
  final List<Map<String, dynamic>> cartItems;
  final ValueChanged<List<Map<String, dynamic>>> onCartUpdated;
  final String assignedMali;

  const AddProductsForNextVisitScreen({
    super.key,
    required this.userID,
    required this.bookingID,
    required this.visitDate,
    required this.cartItems,
    required this.fetchCatalogUrl,
    required this.onCartUpdated,
    this.assignedMali = '',
  });

  @override
  State<AddProductsForNextVisitScreen> createState() =>
      _AddProductsForNextVisitScreenState();
}

class _AddProductsForNextVisitScreenState
    extends State<AddProductsForNextVisitScreen> {
  final TextEditingController _searchController = TextEditingController();

  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _filteredProducts = [];
  late List<Map<String, dynamic>> _cart;

  List<String> _categories = [];
  List<String> _subcategories = [];
  List<String> _consumerSubcategories = [];

  String _selectedCategory = 'All';
  String _selectedSubcategory = 'All';
  String _selectedConsumerSubcategory = 'All';
  String _searchQuery = '';

  PriceSortMode _priceSortMode = PriceSortMode.none;

  bool _isLoading = true;
  String? _errorMessage;
  Timer? _timer;
  DateTime _now = DateTime.now();

  static const Color _darkGreen = Color(0xFF063F20);
  static const Color _gold = Color(0xFFFFB72B);

  static const String _inventoryUrl =
      'https://t88ws5o070.execute-api.ap-south-1.amazonaws.com/fetchInventoryForBooking';

  @override
  void initState() {
    super.initState();

    _cart = List<Map<String, dynamic>>.from(widget.cartItems);
    _fetchProducts();

    _searchController.addListener(() {
      _updateSearchQuery(_searchController.text);
    });

    _timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted) return;
      setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> _copyCartItems(List<Map<String, dynamic>> items) {
    return items
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

  void _syncCartToParent() {
    widget.onCartUpdated(_copyCartItems(_cart));
  }

  int _sortByTitle(Map<String, dynamic> a, Map<String, dynamic> b) {
    final t1 = (a['title'] ?? '').toString().toLowerCase();
    final t2 = (b['title'] ?? '').toString().toLowerCase();
    return t1.compareTo(t2);
  }

  double _toPrice(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value.toString()) ?? 0;
  }

  int? _status(Map<String, dynamic> item) {
    final raw = item['status'] ?? item['Status'];
    if (raw is int) return raw;
    if (raw is num && raw == raw.toInt()) return raw.toInt();
    return int.tryParse(raw?.toString().trim() ?? '');
  }

  int _stock(Map<String, dynamic> item) {
    final raw = item['availableQuantity'] ?? item['quantity'] ?? 0;
    final stock = raw is num ? raw.toInt() : int.tryParse(raw.toString()) ?? 0;
    return stock < 0 ? 0 : stock;
  }

  bool _isProductAvailable(Map<String, dynamic> product) =>
      _status(product) == 2 && _stock(product) > 0;

  // The customer catalogue must contain status=2 only. This is also
  // enforced here so an API accidentally returning admin inventory cannot
  // expose products to customers.
  bool _reconcileCart(List<Map<String, dynamic>> products) {
    final bySku = <String, Map<String, dynamic>>{
      for (final p in products) (p['skuID'] ?? '').toString(): p,
    };
    bool changed = false;
    _cart.removeWhere((item) {
      final product = bySku[(item['skuID'] ?? '').toString()];
      final remove = product == null || _stock(product) == 0;
      if (remove) changed = true;
      return remove;
    });
    for (final item in _cart) {
      final product = bySku[(item['skuID'] ?? '').toString()]!;
      final currentQty = int.tryParse('${item['quantity'] ?? 0}') ?? 0;
      final maxQty = _stock(product);
      if (currentQty > maxQty) {
        item['quantity'] = maxQty;
        changed = true;
      }
    }
    return changed;
  }

  Future<void> _fetchProducts() async {
    try {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });

      final response = await http.get(Uri.parse(_inventoryUrl));
      if (response.statusCode != 200) {
        throw Exception('Catalogue HTTP ${response.statusCode}');
      }

      final decoded = jsonDecode(response.body);
      // Supports existing raw-list API and an optional {items:[...]} API.
      final List<dynamic> list = decoded is List
          ? decoded
          : decoded is Map && decoded['items'] is List
          ? decoded['items'] as List<dynamic>
          : throw const FormatException('Unexpected catalogue response');

      final products = list
          .whereType<Map>()
          .map((item) => _normalizeInventoryProduct(Map<String, dynamic>.from(item)))
          .where((p) =>
      _status(p) == 2 &&
          (p['title'] ?? '').toString().trim().isNotEmpty &&
          (p['skuID'] ?? '').toString().trim().isNotEmpty)
          .toList()
        ..sort(_sortByTitle);

      if (!mounted) return;
      final cartChanged = _reconcileCart(products);
      final otherCategories = products
          .map((p) => (p['category'] ?? '').toString())
          .where((c) => c.isNotEmpty && !_categoryOrder.contains(c))
          .toSet()
          .toList()..sort();
      setState(() {
        _products = products;
        _categories = [
          for (final category in _categoryOrder)
            if (products.any((p) => p['category'] == category)) category,
          ...otherCategories,
        ];
        _selectedCategory = _categories.isNotEmpty ? _categories.first : 'All';
        _setupSubcategories(_selectedCategory);
        _applyFilters();
        _isLoading = false;
      });
      if (cartChanged) {
        _syncCartToParent();
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Cart updated to reflect current product availability.'),
        ));
      }
    } catch (e) {
      debugPrint('Catalogue fetch error: $e');
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Unable to load products. Please try again.';
      });
    }
  }

  Map<String, dynamic> _normalizeInventoryProduct(Map<String, dynamic> raw) {
    String value(List<String> keys) {
      for (final key in keys) {
        if (raw[key] != null) return raw[key].toString().trim();
      }
      return '';
    }

    return {
      ...raw,
      'title': value(['title', 'Title', 'name', 'Name', 'itemName', 'productName']),
      'skuID': value(['skuID', 'skuId', 'SKU', 'sku', 'itemID', 'id']),
      'price': raw['price'] ?? raw['Price'] ?? raw['sellingPrice'] ?? raw['rate'] ?? 0,
      'Image_1': value(['Image_1', 'imageUrl', 'imageURL', 'image']),
      'category': value(['category', 'Category']),
      'subcategory': value(['subcategory', 'subCategory', 'Subcategory']),
      'consumerSubcategory': value([
        'consumerSubcategory', 'ConsumerSubcategory', 'consumer_subcategory'
      ]),
      'status': _status(raw),
      'availableQuantity': _stock(raw),
    };
  }

  static const _categoryOrder = [
    'Plants', 'Pots & Planters', 'Gardening Essentials', 'Gardening Tools'
  ];

  static const Map<String, List<String>> _subcategoryOrder = {
    'Plants': ['Indoor', 'Outdoor', 'Creepers', 'Herbs & Veggies', 'Seeds'],
    'Pots & Planters': [
      'Ceramic Pots', 'FRP Pots', 'Metal', 'Plastic', 'Terracotta', 'Grow Bags'
    ],
    'Gardening Essentials': [
      'Coir Products', 'Watering Cans', 'Plant Stands',
      'Potting Mix', 'Miscellaneous'
    ],
  };

  static const Map<String, List<String>> _thirdLevelOrder = {
    'Indoor': ['Table Top (Small)', 'Floor XL Plants'],
    'Outdoor': ['Foliage', 'Flowering', 'Seasonal'],
  };

  void _setupSubcategories(String category) {
    final available = _products
        .where((p) => p['category'] == category)
        .map((p) => (p['subcategory'] ?? '').toString())
        .where((s) => s.isNotEmpty)
        .toSet();
    final ordering = _subcategoryOrder[category] ?? const <String>[];
    _subcategories = [
      'All',
      ...ordering.where(available.contains),
      ...(available.difference(ordering.toSet()).toList()..sort()),
    ];
    _selectedSubcategory = 'All';
    _setupConsumerSubcategories();
  }

  void _setupConsumerSubcategories() {
    final available = _products
        .where((p) =>
    p['category'] == _selectedCategory &&
        (_selectedSubcategory == 'All' ||
            p['subcategory'] == _selectedSubcategory))
        .map((p) => (p['consumerSubcategory'] ?? '').toString())
        .where((s) => s.isNotEmpty)
        .toSet();
    final ordering = _thirdLevelOrder[_selectedSubcategory] ?? const <String>[];
    _consumerSubcategories = [
      'All',
      ...ordering.where(available.contains),
      ...(available.difference(ordering.toSet()).toList()..sort()),
    ];
    _selectedConsumerSubcategory = 'All';
  }

  void _applyCategoryFilter(String category) {
    setState(() {
      _selectedCategory = category;
      _setupSubcategories(category);
      _applyFilters();
    });
  }

  void _applySubcategoryFilter(String subcategory) {
    setState(() {
      _selectedSubcategory = subcategory;
      _setupConsumerSubcategories();
      _applyFilters();
    });
  }

  void _updateSearchQuery(String query) {
    setState(() {
      _searchQuery = query.trim().toLowerCase();
      _applyFilters();
    });
  }

  void _applyFilters() {
    // Search globally across the catalogue (Blinkit-style); browsing uses
    // the selected category, rail subcategory and optional third level.
    var filtered = _products.where((product) {
      if (_searchQuery.isNotEmpty) {
        return [
          'title', 'skuID', 'category', 'subcategory', 'consumerSubcategory'
        ].any((key) =>
            (product[key] ?? '').toString().toLowerCase().contains(_searchQuery));
      }
      if (product['category'] != _selectedCategory) return false;
      if (_selectedSubcategory != 'All' &&
          product['subcategory'] != _selectedSubcategory) return false;
      if (_selectedConsumerSubcategory != 'All' &&
          product['consumerSubcategory'] != _selectedConsumerSubcategory) return false;
      return true;
    }).toList();

    if (_priceSortMode == PriceSortMode.lowToHigh) {
      filtered.sort((a, b) => _toPrice(a['price']).compareTo(_toPrice(b['price'])));
    } else if (_priceSortMode == PriceSortMode.highToLow) {
      filtered.sort((a, b) => _toPrice(b['price']).compareTo(_toPrice(a['price'])));
    } else {
      filtered.sort(_sortByTitle);
    }
    _filteredProducts = filtered;
  }

  DateTime? _parseVisitDate(String dateStr) {
    try {
      final parts = dateStr.split('-');
      if (parts.length != 3) return null;

      final day = int.parse(parts[0]);
      final month = int.parse(parts[1]);
      final yearRaw = int.parse(parts[2]);
      final year = parts[2].length == 2 ? 2000 + yearRaw : yearRaw;

      return DateTime(year, month, day);
    } catch (_) {
      return null;
    }
  }

  DateTime? _getProductOrderingCutoff() {
    final visitDate = _parseVisitDate(widget.visitDate);
    if (visitDate == null) return null;

    final previousDay = visitDate.subtract(const Duration(days: 1));

    return DateTime(
      previousDay.year,
      previousDay.month,
      previousDay.day,
      15,
      30,
    );
  }

  String _getProductOrderingCountdown() {
    final cutoff = _getProductOrderingCutoff();
    if (cutoff == null) return 'Ordering date unavailable';

    final diff = cutoff.difference(_now);

    if (diff.isNegative || diff.inSeconds <= 0) {
      return 'Ordering closed';
    }

    final hours = diff.inHours;
    final minutes = diff.inMinutes.remainder(60);

    if (hours <= 0) return 'Ordering closes in $minutes mins';

    return 'Ordering closes in $hours hrs $minutes mins';
  }

  int _qtyOf(String skuID) {
    final index = _cart.indexWhere((e) => e['skuID'] == skuID);
    if (index == -1) return 0;

    return int.tryParse((_cart[index]['quantity'] ?? 0).toString()) ?? 0;
  }

  bool _isOrderingOpen() {
    final cutoff = _getProductOrderingCutoff();

    if (cutoff == null) {
      return false;
    }

    return DateTime.now().isBefore(cutoff);
  }

  void _showOrderingClosedMessage() {
    final cutoff = _getProductOrderingCutoff();

    String message = 'Ordering window for this visit is closed.';

    if (cutoff != null) {
      final dateText =
          '${cutoff.day.toString().padLeft(2, '0')}-${cutoff.month.toString().padLeft(2, '0')}-${cutoff.year}';
      message =
      'Ordering window closed on $dateText at 3:30 PM. You can add products for your next eligible visit.';
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: Colors.red,
      ),
    );
  }

  void _updateQty(Map<String, dynamic> product, int delta) {
    if (!_isOrderingOpen()) {
      _showOrderingClosedMessage();
      return;
    }
    final stock = _stock(product);
    final current = _qtyOf((product['skuID'] ?? '').toString());
    if (delta > 0 && (_status(product) != 2 || current >= stock)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(stock == 0
            ? 'OUT OF STOCK'
            : 'Only $stock units available for this product.'),
      ));
      return;
    }

    setState(() {
      final index = _cart.indexWhere((item) => item['skuID'] == product['skuID']);
      if (index == -1 && delta > 0) {
        _cart.add({...product, 'quantity': 1});
      } else if (index != -1) {
        final next = current + delta;
        if (next <= 0) {
          _cart.removeAt(index);
        } else {
          _cart[index]['quantity'] = next;
        }
      }
    });
    _syncCartToParent();
  }

  Future<void> _openCart() async {
    if (!_isOrderingOpen()) {
      _showOrderingClosedMessage();
      return;
    }

    final result = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CartScreen(
          cartItems: _copyCartItems(_cart),
          bookingID: widget.bookingID,
          userID: widget.userID,
          date: widget.visitDate,
          assignedMali: widget.assignedMali,
          onCartUpdated: (updatedCart) {
            final copiedCart = _copyCartItems(updatedCart);

            if (mounted) {
              setState(() {
                _cart = copiedCart;
              });
            }

            widget.onCartUpdated(copiedCart);
          },
        ),
      ),
    );

    if (!mounted) return;

    if (result is Map && result['orderConfirmed'] == true) {
      setState(() {
        _cart = [];
      });

      _syncCartToParent();

      Navigator.pop(context, {
        'orderConfirmed': true,
        'cartItems': <Map<String, dynamic>>[],
      });
      return;
    }

    if (result is Map && result['cartItems'] != null) {
      final updatedCart = List<Map<String, dynamic>>.from(result['cartItems']);

      setState(() {
        _cart = _copyCartItems(updatedCart);
      });

      _syncCartToParent();
      return;
    }

    // Backward compatibility with older CartScreen versions.
    if (result == true) {
      setState(() {
        _cart = [];
      });

      _syncCartToParent();
      Navigator.pop(context, true);
    }
  }

  void _openImagePreview(Map<String, dynamic> product) {
    final imageUrl = (product['Image_1'] ?? '').toString();
    final title = (product['title'] ?? 'Product Image').toString();

    if (imageUrl.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No image available')),
      );
      return;
    }

    showDialog(
      context: context,
      barrierColor: Colors.black.withOpacity(0.95),
      builder: (_) {
        return Dialog.fullscreen(
          backgroundColor: Colors.black,
          child: SafeArea(
            child: Stack(
              children: [
                Center(
                  child: InteractiveViewer(
                    minScale: 0.8,
                    maxScale: 5.0,
                    panEnabled: true,
                    scaleEnabled: true,
                    child: Image.network(
                      imageUrl,
                      fit: BoxFit.contain,
                      loadingBuilder: (context, child, loadingProgress) {
                        if (loadingProgress == null) return child;

                        return const Center(
                          child: CircularProgressIndicator(
                            color: Colors.white,
                          ),
                        );
                      },
                      errorBuilder: (_, __, ___) {
                        return const Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.broken_image,
                              color: Colors.white70,
                              size: 60,
                            ),
                            SizedBox(height: 12),
                            Text(
                              'Unable to load image',
                              style: TextStyle(color: Colors.white70),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
                Positioned(
                  top: 12,
                  left: 12,
                  right: 60,
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Positioned(
                  top: 8,
                  right: 8,
                  child: CircleAvatar(
                    backgroundColor: Colors.white.withOpacity(0.15),
                    child: IconButton(
                      icon: const Icon(Icons.close, color: Colors.white),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ),
                ),
                Positioned(
                  bottom: 20,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: const Text(
                        'Pinch to zoom • Drag to move',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _sortByPriceButton() {
    String label = 'Sort';

    if (_priceSortMode == PriceSortMode.lowToHigh) {
      label = 'Low';
    } else if (_priceSortMode == PriceSortMode.highToLow) {
      label = 'High';
    }

    return GestureDetector(
      onTap: () {
        setState(() {
          if (_priceSortMode == PriceSortMode.none) {
            _priceSortMode = PriceSortMode.lowToHigh;
          } else if (_priceSortMode == PriceSortMode.lowToHigh) {
            _priceSortMode = PriceSortMode.highToLow;
          } else {
            _priceSortMode = PriceSortMode.none;
          }

          _applyFilters();
        });
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            _priceSortMode == PriceSortMode.highToLow
                ? Icons.arrow_downward_rounded
                : Icons.arrow_upward_rounded,
            size: 15,
            color: _priceSortMode == PriceSortMode.none
                ? AppColors.textSecondary
                : _gold,
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: AppTextStyles.caption.copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: _priceSortMode == PriceSortMode.none
                  ? AppColors.textSecondary
                  : _gold,
            ),
          ),
        ],
      ),
    );
  }

  Widget _waterDropCard({
    required Widget child,
    double? width,
    double? height,
    double radius = 24,
    EdgeInsets padding = EdgeInsets.zero,
  }) {
    return Container(
      constraints: BoxConstraints(
        minWidth: width ?? 80,
        minHeight: height ?? 42,
      ),
      child: LiquidGlassInstructionCard(
        radius: radius,
        minHeight: height ?? 42,
        padding: padding,
        child: child,
      ),
    );
  }

  Widget _enhanceHeader() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Enhance Your Next Visit',
                style: AppTextStyles.sectionTitle.copyWith(
                  fontWeight: FontWeight.w500,
                  color: _darkGreen,
                ),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  const Icon(
                    Icons.timer_outlined,
                    size: 13,
                    color: AppColors.textSecondary,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      _getProductOrderingCountdown(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.caption.copyWith(
                        color: AppColors.textSecondary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: const Color(0xFFFFE3E3),
            borderRadius: BorderRadius.circular(9),
          ),
          child: const Text(
            'SHOP NOW',
            style: TextStyle(
              fontSize: 8,
              fontWeight: FontWeight.w900,
              color: Color(0xFFC93535),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildProductLoadingSkeleton() {
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
      itemCount: 6,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 14,
        crossAxisSpacing: 14,
        childAspectRatio: 0.65,
      ),
      itemBuilder: (_, __) {
        return LiquidGlassInstructionCard(
          radius: 24,
          minHeight: 0,
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                height: 108,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: AppColors.primaryColor.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              const SizedBox(height: 12),
              Container(
                height: 12,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: AppColors.primaryColor.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
              const SizedBox(height: 8),
              Container(
                height: 12,
                width: 90,
                decoration: BoxDecoration(
                  color: AppColors.primaryColor.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
              const Spacer(),
              Container(
                height: 18,
                width: 58,
                decoration: BoxDecoration(
                  color: AppColors.primaryColor.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _searchBar() {
    return _waterDropCard(
      radius: 22,
      height: 50,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        children: [
          const Icon(Icons.search_rounded, color: AppColors.textSecondary),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: _searchController,
              style: AppTextStyles.body,
              decoration: InputDecoration(
                hintText: 'Search products...',
                hintStyle: AppTextStyles.body.copyWith(
                  color: AppColors.textSecondary,
                ),
                border: InputBorder.none,
              ),
            ),
          ),
          if (_searchQuery.isNotEmpty)
            GestureDetector(
              onTap: () {
                _searchController.clear();
                _updateSearchQuery('');
              },
              child: const Icon(
                Icons.close_rounded,
                size: 20,
                color: AppColors.textSecondary,
              ),
            ),
        ],
      ),
    );
  }

  Widget _categoryBar() {
    if (_categories.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 46,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _categories.length,
        separatorBuilder: (_, __) => const SizedBox(width: 9),
        itemBuilder: (_, index) {
          final category = _categories[index];
          final selected = category == _selectedCategory && _searchQuery.isEmpty;
          return ActionChip(
            onPressed: () {
              _searchController.clear();
              _applyCategoryFilter(category);
            },
            backgroundColor: selected ? _gold.withValues(alpha: 0.25) : Colors.white,
            side: BorderSide(color: selected ? _gold : Colors.grey.shade300),
            label: Text(category, style: TextStyle(
              fontSize: 12, fontWeight: FontWeight.w700,
              color: _darkGreen,
            )),
          );
        },
      ),
    );
  }

  Widget _thirdLevelBar() {
    if (_selectedSubcategory == 'All' || _consumerSubcategories.length <= 1) {
      return const SizedBox.shrink();
    }
    return SizedBox(
      height: 41,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _consumerSubcategories.length,
        separatorBuilder: (_, __) => const SizedBox(width: 6),
        itemBuilder: (_, index) {
          final name = _consumerSubcategories[index];
          final selected = name == _selectedConsumerSubcategory;
          return ChoiceChip(
            selected: selected,
            onSelected: (_) => setState(() {
              _selectedConsumerSubcategory = name;
              _applyFilters();
            }),
            selectedColor: _gold.withValues(alpha: 0.25),
            label: Text(name, style: const TextStyle(fontSize: 11)),
          );
        },
      ),
    );
  }

  // Pick a real catalogue image for each rail category, preferring an
  // in-stock product. No separate category-image data is required.
  String _subcategoryThumbnail(String subcategory) {
    final matching = _products.where((product) =>
    product['category'] == _selectedCategory &&
        (subcategory == 'All' || product['subcategory'] == subcategory) &&
        (product['Image_1'] ?? '').toString().trim().isNotEmpty);
    for (final product in matching) {
      if (_stock(product) > 0) return product['Image_1'].toString();
    }
    return matching.isEmpty ? '' : matching.first['Image_1'].toString();
  }

  Widget _subcategoryRail() {
    if (_subcategories.length <= 1) return const SizedBox.shrink();
    return Container(
      width: 88,
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAF8),
        border: Border(right: BorderSide(color: Colors.grey.shade200)),
      ),
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 4),
        itemCount: _subcategories.length,
        itemBuilder: (_, index) {
          final name = _subcategories[index];
          final selected = name == _selectedSubcategory;
          final thumbnail = _subcategoryThumbnail(name);
          return InkWell(
            onTap: () => _applySubcategoryFilter(name),
            child: Container(
              constraints: const BoxConstraints(minHeight: 91),
              padding: const EdgeInsets.fromLTRB(4, 7, 4, 8),
              decoration: BoxDecoration(
                color: selected ? _gold.withValues(alpha: 0.16) : null,
                border: Border(left: BorderSide(
                  color: selected ? _gold : Colors.transparent, width: 3,
                )),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      width: 48,
                      height: 48,
                      color: Colors.white,
                      child: thumbnail.isEmpty
                          ? const Icon(Icons.local_florist_outlined,
                          size: 23, color: _darkGreen)
                          : Image.network(
                        thumbnail,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const Icon(
                          Icons.local_florist_outlined,
                          size: 23, color: _darkGreen,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    name,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      height: 1.12,
                      color: _darkGreen,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _emptyProductsState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              _errorMessage == null
                  ? Icons.search_off_rounded
                  : Icons.inventory_2_outlined,
              size: 60,
              color: Colors.grey.shade400,
            ),
            const SizedBox(height: 12),
            Text(
              _errorMessage ??
                  (_searchQuery.isNotEmpty
                      ? 'No products found for "$_searchQuery"'
                      : 'No products found'),
              textAlign: TextAlign.center,
              style: AppTextStyles.body.copyWith(
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            TextButton(
              onPressed: _errorMessage == null
                  ? () {
                _searchController.clear();
                _updateSearchQuery('');
              }
                  : _fetchProducts,
              child: Text(_errorMessage == null ? 'Clear search' : 'Retry'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cartButton(int cartCount) {
    return Stack(
      children: [
        IconButton(
          onPressed: _openCart,
          icon: const Icon(Icons.shopping_cart_outlined),
        ),
        if (cartCount > 0)
          Positioned(
            right: 8,
            top: 8,
            child: Container(
              padding: const EdgeInsets.all(5),
              decoration: const BoxDecoration(
                color: Colors.red,
                shape: BoxShape.circle,
              ),
              child: Text(
                '$cartCount',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cartCount = _cart.fold<int>(
      0,
          (sum, item) =>
      sum + (int.tryParse((item['quantity'] ?? 0).toString()) ?? 0),
    );

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, result) {
        _syncCartToParent();
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        appBar: AppBar(
          backgroundColor: Colors.white,
          elevation: 0,
          toolbarHeight: 64,
          foregroundColor: AppColors.textPrimary,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Enhance Your Next Visit',
                style: AppTextStyles.cardTitle.copyWith(
                  color: AppColors.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.timer_outlined,
                    size: 12,
                    color: AppColors.textSecondary,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _getProductOrderingCountdown(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.caption.copyWith(
                      fontSize: 10.5,
                      color: AppColors.textSecondary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            _cartButton(cartCount),
          ],
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
              child: Column(children: [
                Row(children: [
                  Expanded(child: _searchBar()),
                  const SizedBox(width: 10),
                  _sortByPriceButton(),
                ]),
                const SizedBox(height: 6),
                _categoryBar(),
                if (_searchQuery.isEmpty) _thirdLevelBar(),
              ]),
            ),
            Expanded(
              child: _isLoading
                  ? _buildProductLoadingSkeleton()
                  : _errorMessage != null
                  ? _emptyProductsState()
                  : Row(children: [
                if (_searchQuery.isEmpty) _subcategoryRail(),
                Expanded(child: _filteredProducts.isEmpty
                    ? _emptyProductsState()
                    : LayoutBuilder(builder: (context, constraints) {
                  // Compact 2-column layout on phones: roughly
                  // four products visible across two rows.
                  final columns = constraints.maxWidth >= 700 ? 4
                      : constraints.maxWidth >= 490 ? 3 : 2;
                  final tileHeight = columns == 2 ? 213.0 : 228.0;
                  return GridView.builder(
                    padding: const EdgeInsets.fromLTRB(7, 5, 7, 18),
                    itemCount: _filteredProducts.length,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      mainAxisExtent: tileHeight,
                    ),
                    itemBuilder: (_, index) {
                      final product = _filteredProducts[index];
                      final qty = _qtyOf((product['skuID'] ?? '').toString());
                      return _ProductTile(
                        product: product,
                        qty: qty,
                        isAvailable: _isProductAvailable(product),
                        onAdd: () => _updateQty(product, 1),
                        onRemove: () => _updateQty(product, -1),
                        onImageTap: () => _openImagePreview(product),
                      );
                    },
                  );
                })),
              ]),
            ),
          ],
        ),
        bottomNavigationBar: cartCount == 0
            ? null
            : SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: LiquidGlassInstructionCard(
              radius: 28,
              minHeight: 66,
              padding: const EdgeInsets.all(7),
              child: SizedBox(
                height: 52,
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _openCart,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _gold,
                    foregroundColor: Colors.black,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(26),
                    ),
                  ),
                  child: Text(
                    'View Cart ($cartCount)',
                    style: AppTextStyles.bodyLarge.copyWith(
                      color: Colors.black,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ProductTile extends StatelessWidget {
  final Map<String, dynamic> product;
  final int qty;
  final bool isAvailable;
  final VoidCallback onAdd;
  final VoidCallback onRemove;
  final VoidCallback onImageTap;

  const _ProductTile({
    required this.product,
    required this.qty,
    required this.isAvailable,
    required this.onAdd,
    required this.onRemove,
    required this.onImageTap,
  });

  static const Color _darkGreen = Color(0xFF063F20);
  static const Color _gold = Color(0xFFFFB72B);

  @override
  Widget build(BuildContext context) {
    final price = product['price'] ?? 0;
    final imageUrl = (product['Image_1'] ?? '').toString();
    final title = (product['title'] ?? '').toString();
    final category = (product['category'] ?? '').toString();
    final subcategory = (product['subcategory'] ?? '').toString();

    return LiquidGlassInstructionCard(
      radius: 18,
      minHeight: 0,
      padding: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(7),
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GestureDetector(
                  onTap: onImageTap,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      height: 91,
                      width: double.infinity,
                      color: const Color(0xFFF8F8F8),
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: Opacity(
                              opacity: isAvailable ? 1 : 0.42,
                              child: Image.network(
                                imageUrl,
                                fit: BoxFit.cover,
                                loadingBuilder: (_, child, progress) {
                                  if (progress == null) return child;
                                  return const Center(
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  );
                                },
                                errorBuilder: (_, __, ___) => const Center(
                                  child: Icon(Icons.image_outlined),
                                ),
                              ),
                            ),
                          ),
                          if (!isAvailable)
                            Positioned(
                              left: 7,
                              top: 7,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withOpacity(0.68),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: const Text(
                                  'OUT OF STOCK',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 8,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ),
                          Positioned(
                            right: 7,
                            bottom: 7,
                            child: Container(
                              padding: const EdgeInsets.all(5),
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.45),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.zoom_in_rounded,
                                color: Colors.white,
                                size: 16,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.chip.copyWith(
                    fontSize: 10.5,
                    height: 1.12,
                    fontWeight: FontWeight.w800,
                    color: _darkGreen,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subcategory.isNotEmpty ? subcategory : category,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.tiny.copyWith(
                    fontSize: 9.5,
                    color: AppColors.textSecondary,
                  ),
                ),
                const Spacer(),
                Text(
                  '₹$price',
                  style: AppTextStyles.title.copyWith(
                    color: _darkGreen,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ],
            ),
            Positioned(
              right: 0,
              bottom: 0,
              child: !isAvailable
                  ? Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  'Out of stock',
                  style: AppTextStyles.tiny.copyWith(
                    color: Colors.grey.shade700,
                    fontSize: 9,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              )
                  : qty == 0
                  ? GestureDetector(
                onTap: onAdd,
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: _gold,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: _gold.withOpacity(0.45),
                        blurRadius: 14,
                        offset: const Offset(0, 5),
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.add,
                    color: Colors.black,
                    size: 20,
                  ),
                ),
              )
                  : Container(
                height: 34,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(
                  color: _darkGreen,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  children: [
                    GestureDetector(
                      onTap: onRemove,
                      child: const SizedBox(
                        width: 24,
                        child: Icon(
                          Icons.remove,
                          color: Colors.white,
                          size: 16,
                        ),
                      ),
                    ),
                    Text(
                      '$qty',
                      style: AppTextStyles.caption.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    GestureDetector(
                      onTap: onAdd,
                      child: const SizedBox(
                        width: 24,
                        child: Icon(
                          Icons.add,
                          color: Colors.white,
                          size: 16,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

