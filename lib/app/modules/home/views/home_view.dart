import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:face_recog_app/app/core/constants/app_colors.dart';
import 'package:face_recog_app/app/modules/home/controllers/home_controller.dart';
import 'package:face_recog_app/app/widgets/home_action_card.dart';

class HomeView extends GetView<HomeController> {
  const HomeView({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          "Face Recognition App",
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: AppColors.primary,
        elevation: 0,
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const SizedBox(height: 16),
                Container(
                  margin: const EdgeInsets.symmetric(
                    horizontal: 24.0,
                    vertical: 12.0,
                  ),
                  padding: const EdgeInsets.all(20.0),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.grey.shade300),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.04),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Obx(() {
                    final faces = controller.registeredFaces;
                    if (faces.isEmpty) {
                      return Column(
                        children: [
                          Icon(
                            Icons.no_accounts_outlined,
                            size: 56,
                            color: Colors.grey.shade400,
                          ),
                          const SizedBox(height: 10),
                          const Text(
                            "No Face Registered",
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              color: Colors.black87,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            "Tap 'Register' below to take and save your face photo.",
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        ],
                      );
                    }

                    final latest = faces.first;
                    final hasPhoto = File(latest.photoPath).existsSync();

                    return Column(
                      children: [
                        Stack(
                          alignment: Alignment.bottomRight,
                          children: [
                            CircleAvatar(
                              radius: 42,
                              backgroundColor:
                                  AppColors.primary.withValues(alpha: 0.15),
                              backgroundImage: hasPhoto
                                  ? FileImage(File(latest.photoPath))
                                  : null,
                              child: hasPhoto
                                  ? null
                                  : const Icon(
                                      Icons.person_rounded,
                                      size: 42,
                                      color: AppColors.primary,
                                    ),
                            ),
                            Container(
                              padding: const EdgeInsets.all(3),
                              decoration: const BoxDecoration(
                                color: AppColors.success,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.check,
                                size: 14,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          latest.name,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 17,
                            color: Colors.black87,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          faces.length == 1
                              ? "1 face registered locally"
                              : "${faces.length} faces registered locally",
                          style: TextStyle(
                            fontSize: 13,
                            color: Colors.grey.shade600,
                          ),
                        ),
                        if (faces.length > 1) ...[
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            alignment: WrapAlignment.center,
                            children: faces.map((face) {
                              final exists = File(face.photoPath).existsSync();
                              return Chip(
                                avatar: CircleAvatar(
                                  backgroundImage: exists
                                      ? FileImage(File(face.photoPath))
                                      : null,
                                  child: exists
                                      ? null
                                      : const Icon(Icons.person, size: 14),
                                ),
                                label: Text(face.name),
                                deleteIcon: const Icon(Icons.close, size: 16),
                                onDeleted: () => controller.deleteFace(face),
                              );
                            }).toList(),
                          ),
                        ] else ...[
                          const SizedBox(height: 8),
                          TextButton.icon(
                            onPressed: () => controller.deleteFace(latest),
                            icon: const Icon(
                              Icons.delete_outline,
                              size: 18,
                              color: AppColors.error,
                            ),
                            label: const Text(
                              "Remove",
                              style: TextStyle(color: AppColors.error),
                            ),
                          ),
                        ],
                      ],
                    );
                  }),
                ),
                const SizedBox(height: 20),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16.0),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          HomeActionCard(
                            label: "Register",
                            icon: Icons.camera_alt_rounded,
                            backgroundColor: AppColors.registerCard,
                            onTap: controller.goToRegister,
                          ),
                          HomeActionCard(
                            label: "Verify",
                            icon: Icons.face_rounded,
                            backgroundColor: AppColors.verifyCard,
                            onTap: controller.goToVerify,
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      _MultiFaceActionTile(onTap: controller.goToMultiFace),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MultiFaceActionTile extends StatelessWidget {
  final VoidCallback onTap;

  const _MultiFaceActionTile({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8.0),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
          decoration: BoxDecoration(
            color: AppColors.multiFaceCard,
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: AppColors.multiFaceCard.withValues(alpha: 0.35),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: const Row(
            children: [
              Icon(
                Icons.groups_rounded,
                size: 40,
                color: Colors.white,
              ),
              SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "Multi Face Recognition",
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 18,
                        color: Colors.white,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      "Detect & recognize multiple faces at once",
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.white70,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.arrow_forward_ios_rounded,
                size: 18,
                color: Colors.white,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
