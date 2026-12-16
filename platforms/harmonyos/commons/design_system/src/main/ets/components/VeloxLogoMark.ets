// Exact 1:1 vector Velox Brand Logo (1024x1024 logical design box) backed by GPU-cached
// app.media.velox_logo / app.media.velox_mark SVG resources (modeled on RokLogoMark.ets).

@Component
export struct VeloxLogoMark {
  @Prop logoSize: number = 32;
  @Prop glyphOnly: boolean = false;

  build() {
    Image(this.glyphOnly ? $r('app.media.velox_mark') : $r('app.media.velox_logo'))
      .width(this.logoSize)
      .height(this.logoSize)
      .objectFit(ImageFit.Contain)
      .draggable(false)
  }
}
