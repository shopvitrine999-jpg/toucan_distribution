class CustomerModel {
  final String? id;
  final String? localId;
  final String name;
  final String? phone;
  final String? businessType;
  final String? address;
  final String? area;
  final String? notes;
  final String status;
  final String? createdBy;
  final DateTime? createdAt;
  final bool isPendingSync;

  const CustomerModel({
    this.id,
    this.localId,
    required this.name,
    this.phone,
    this.businessType,
    this.address,
    this.area,
    this.notes,
    this.status = 'pending',
    this.createdBy,
    this.createdAt,
    this.isPendingSync = false,
  });

  bool get isApproved => status == 'approved' && !isPendingSync;

  String get statusLabelAr {
    if (isPendingSync) return 'بانتظار المزامنة';
    switch (status) {
      case 'approved':
        return 'معتمد';
      case 'rejected':
        return 'مرفوض';
      default:
        return 'بانتظار الاعتماد';
    }
  }

  factory CustomerModel.fromJson(Map<String, dynamic> json) {
    return CustomerModel(
      id: json['id']?.toString(),
      localId: json['local_id']?.toString(),
      name: (json['name'] ?? '').toString(),
      phone: json['phone']?.toString(),
      businessType: json['business_type']?.toString(),
      address: json['address']?.toString(),
      area: json['area']?.toString(),
      notes: json['notes']?.toString(),
      status: (json['status'] ?? 'pending').toString(),
      createdBy: json['created_by']?.toString(),
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
      isPendingSync: json['is_pending_sync'] == true,
    );
  }

  Map<String, dynamic> toCacheJson() {
    return {
      'id': id,
      'local_id': localId,
      'name': name,
      'phone': phone,
      'business_type': businessType,
      'address': address,
      'area': area,
      'notes': notes,
      'status': status,
      'created_by': createdBy,
      'created_at': createdAt?.toIso8601String(),
      'is_pending_sync': isPendingSync,
    };
  }

  Map<String, dynamic> toInsertPayload(String userId) {
    return {
      'name': name.trim(),
      'phone': (phone ?? '').trim().isEmpty ? null : phone!.trim(),
      'business_type':
          (businessType ?? '').trim().isEmpty ? null : businessType!.trim(),
      'address': (address ?? '').trim().isEmpty ? null : address!.trim(),
      'area': (area ?? '').trim().isEmpty ? null : area!.trim(),
      'notes': (notes ?? '').trim().isEmpty ? null : notes!.trim(),
      'created_by': userId,
      'status': 'pending',
    };
  }
}
