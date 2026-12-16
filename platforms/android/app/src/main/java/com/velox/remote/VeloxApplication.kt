package com.velox.remote

import android.app.Application
import com.velox.remote.data.PreferencesStore
import com.velox.remote.data.VeloxRepository
import com.velox.remote.domain.usecase.ConfigureDisplayUseCase
import com.velox.remote.domain.usecase.ConnectPeerUseCase

/**
 * Manual Dependency Injection container following Google's Modern Android Development (MAD)
 * guidance, wiring the Data layer singletons to pure-Kotlin Domain use cases.
 */
class AppContainer(application: Application) {
    val preferencesStore: PreferencesStore = PreferencesStore(application.applicationContext)
    val repository: VeloxRepository = VeloxRepository(
        context = application.applicationContext,
        preferencesStore = preferencesStore,
    )
    val connectPeerUseCase: ConnectPeerUseCase = ConnectPeerUseCase(repository)
    val configureDisplayUseCase: ConfigureDisplayUseCase = ConfigureDisplayUseCase(repository)
}

class VeloxApplication : Application() {
    lateinit var appContainer: AppContainer
        private set

    override fun onCreate() {
        super.onCreate()
        appContainer = AppContainer(this)
        appContainer.repository.initialize()
    }

    override fun onTerminate() {
        appContainer.repository.shutdown()
        super.onTerminate()
    }
}
