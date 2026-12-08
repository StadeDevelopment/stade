# Deneysel zorunlu PQ ratchet alıcısı

Mevcut bir eş ML-KEM anahtarı ve yerel kapsülden çıkarma anahtarı bulunan bir oturumda yeni DH adımının ML-KEM şifreli metni taşıması gerekir. Başlık sürümü ve snapshot şeması değişmez. Eski eşler şifreli metni atlıyorsa yeni adım reddedilir. Klasik başlayan mevcut profiller için bu deney, cihaz eşleştirmesi protokolünün yerini almaz. Dağıtım öncesinde eski snapshot ve oturum davranışı bağımsız güvenlik incelemesine tabidir.
