import UIKit
import Photos

class ViewController: UIViewController {

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.text = "TRUST STORE\nأداة النقل جاهزة"
        label.textColor = .systemYellow
        label.textAlignment = .center
        label.numberOfLines = 0
        label.font = UIFont.boldSystemFont(ofSize: 24)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let statusLabel: UILabel = {
        let label = UILabel()
        label.textColor = .systemGreen
        label.textAlignment = .center
        label.numberOfLines = 0
        label.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private lazy var permissionButton: UIButton = {
        let button = UIButton(type: .system)
        button.setTitle("منح إذن الصور", for: .normal)
        button.setTitleColor(.white, for: .normal)
        button.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.85)
        button.layer.cornerRadius = 10
        button.titleLabel?.font = UIFont.boldSystemFont(ofSize: 16)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: #selector(grantPhotoPermissionTapped), for: .touchUpInside)
        return button
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        view.addSubview(titleLabel)
        view.addSubview(statusLabel)
        view.addSubview(permissionButton)

        NSLayoutConstraint.activate([
            titleLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -70),

            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 24),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),

            permissionButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            permissionButton.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 24),
            permissionButton.widthAnchor.constraint(equalToConstant: 200),
            permissionButton.heightAnchor.constraint(equalToConstant: 44)
        ])

        // طلب الإذن تلقائياً عند تشغيل التطبيق
        requestPhotoAccess()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateStatusLabel()
    }

    // MARK: - Photos

    private func requestPhotoAccess() {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            DispatchQueue.main.async {
                // تحديث حالة الواجهة
                self.updateStatusLabel(with: status)
            }
        }
    }

    private func updateStatusLabel(with status: PHAuthorizationStatus? = nil) {
        let current = status ?? PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch current {
        case .authorized:
            statusLabel.text = "✅ تم منح إذن الصور"
            statusLabel.textColor = .systemGreen
        case .limited:
            statusLabel.text = "تم منح إذن محدود للصور"
            statusLabel.textColor = .systemYellow
        case .notDetermined:
            statusLabel.text = "لم يتم طلب إذن الصور بعد"
            statusLabel.textColor = .lightGray
        case .denied, .restricted:
            statusLabel.text = "إذن الصور مرفوض — اضغط الزر لفتح الإعدادات"
            statusLabel.textColor = .systemRed
        @unknown default:
            statusLabel.text = "حالة إذن الصور غير معروفة"
            statusLabel.textColor = .lightGray
        }
    }

    @objc private func grantPhotoPermissionTapped() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .notDetermined:
            requestPhotoAccess()
        case .denied, .restricted:
            openAppSettings()
        default:
            updateStatusLabel(with: status)
        }
    }

    private func openAppSettings() {
        UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
    }
}
